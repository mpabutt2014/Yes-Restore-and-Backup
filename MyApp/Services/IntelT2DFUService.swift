//
//  IntelT2DFUService.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import Foundation
import os

/// Thread-safe 30-minute handoff store connecting Intel T2 DFU Restore / USB DFU
/// Hardware Probe directly to Intel Target Disk Mode Restore so completely blank
/// T2 SSDs automatically get their exact Intel Mac model + latest compatible macOS DMG.
nonisolated final class RecentT2DFUHandoffStore: @unchecked Sendable {
    static let shared = RecentT2DFUHandoffStore()

    private let lock = OSAllocatedUnfairLock(initialState: [RecentT2DFUHandoffRecord]())
    private let persistQueue = DispatchQueue(label: "com.yesrestorebackup.t2handoff.persist", qos: .utility)
    private let defaults: UserDefaults
    private let defaultsKey: String

    init(defaults: UserDefaults = .standard, defaultsKey: String = "YesRestore.RecentT2DFUHandoffRecords.v1") {
        self.defaults = defaults
        self.defaultsKey = defaultsKey
        if let data = defaults.data(forKey: defaultsKey),
           let decoded = try? JSONDecoder().decode([RecentT2DFUHandoffRecord].self, from: data) {
            let fresh = decoded.filter(\.isFresh)
            lock.withLock { $0 = fresh }
        }
    }

    convenience init(defaults: UserDefaults, storageKey: String) {
        self.init(defaults: defaults, defaultsKey: storageKey)
    }

    func record(_ entry: RecentT2DFUHandoffRecord) {
        lock.withLock { records in
            var next = records.filter { $0.isFresh && !ECIDNormalizer.matches($0.ecid, entry.ecid) }
            next.insert(entry, at: 0)
            if next.count > 10 {
                next = Array(next.prefix(10))
            }
            records = next
        }
        persistLatest()
    }

    func latestFreshRecord() -> RecentT2DFUHandoffRecord? {
        lock.withLock { records in
            records = records.filter(\.isFresh)
            return records.first
        }
    }

    /// Returns the most recent fresh AND unconsumed T2 DFU handoff record (one-shot safety against stale reuse).
    func latestAvailableRecord() -> RecentT2DFUHandoffRecord? {
        lock.withLock { records in
            records = records.filter(\.isFresh)
            return records.first(where: \.isAvailableForHandoff)
        }
    }

    func markConsumed(ecid: String, diskID: String) {
        let normTarget = IntelT2DFUService.normalizeECID(ecid)
        lock.withLock { records in
            let next = records.filter(\.isFresh).map { rec -> RecentT2DFUHandoffRecord in
                guard IntelT2DFUService.normalizeECID(rec.ecid) == normTarget else { return rec }
                return RecentT2DFUHandoffRecord(
                    macModelIdentifier: rec.macModelIdentifier,
                    iBridgeIdentifier: rec.iBridgeIdentifier,
                    marketingName: rec.marketingName,
                    aNumber: rec.aNumber,
                    ecid: rec.ecid,
                    sourceLabel: rec.sourceLabel,
                    recordedAt: rec.recordedAt,
                    consumedAt: Date(),
                    consumedByDiskID: diskID
                )
            }
            records = next
        }
        persistLatest()
    }

    func clearAll() {
        persistQueue.sync {
            lock.withLock { $0.removeAll() }
            defaults.removeObject(forKey: defaultsKey)
        }
    }

    private func persistLatest() {
        persistQueue.sync {
            let snapshot = lock.withLock { $0 }
            if let data = try? JSONEncoder().encode(snapshot) {
                defaults.set(data, forKey: defaultsKey)
            }
        }
    }
}

/// Dedicated Intel T2 DFU (BridgeOS) Engine.
/// Strictly isolated to Intel Macs with Apple T2 Security Chip (`iBridge2,*`, `CPID:0x8012`).
/// Never touches Apple Silicon Macs, iOS devices, or the Host MacBook.
nonisolated final class IntelT2DFUService: Sendable {
    private let processRegistry = AppleSiliconProcessRegistry()

    init() {}

    // MARK: - Intel T2 Catalog Loader (16 Official T2 Macs)

    nonisolated func loadCatalog(from bundle: Bundle = .main) -> [IntelT2MacModel] {
        let candidateBundles: [Bundle] = [bundle, Bundle(for: AppController.self)]
        for candidate in candidateBundles {
            if let url = candidate.url(forResource: "intel_t2_models", withExtension: "json")
                ?? candidate.url(forResource: "intel_t2_models", withExtension: "json", subdirectory: "Resources"),
               let data = try? Data(contentsOf: url),
               let file = try? JSONDecoder().decode(IntelT2ModelCatalogFile.self, from: data),
               !file.models.isEmpty {
                return file.models
            }
        }
        return []
    }

    // MARK: - Native USB Read-Only T2 Hardware Probe (CPID:8012 + BDID -> Exact Model!)

    /// Probes connected Apple USB DFU / Recovery devices directly via `ioreg -p IOUSB -l -w 0`
    /// without writing a single byte. Works even when Apple Configurator (`cfgutil`) is not
    /// installed OR when the T2 Mac's internal SSD is 100% blank after DFU erase!
    nonisolated func probeNativeT2USBDFUDevices(catalog: [IntelT2MacModel]) async -> [IntelT2USBDFUProbeHit] {
        await Task.detached(priority: .userInitiated) {
            let ioregOut = Self.runSyncCommand(
                executable: "/usr/sbin/ioreg",
                arguments: ["-p", "IOUSB", "-l", "-w", "0"],
                timeout: 8
            )
            var hits = Self.parseIORegT2DFUHits(fromText: ioregOut.stdout, catalog: catalog)

            if hits.isEmpty {
                let spOut = Self.runSyncCommand(
                    executable: "/usr/sbin/system_profiler",
                    arguments: ["SPUSBDataType"],
                    timeout: 8
                )
                hits = Self.parseIORegT2DFUHits(fromText: spOut.stdout, catalog: catalog)
            }
            return hits
        }.value
    }

    /// Pure parser for Apple USB DFU/Recovery serial descriptors (`CPID:8012 ... BDID:3F ... ECID:...`).
    /// Strictly requires `CPID:8012` (Apple T2 SoC) so Apple Silicon Macs (`CPID:8103`, `8112`, `6000`, etc.)
    /// and iOS devices are NEVER misidentified as Intel T2 Macs.
    nonisolated static func parseIORegT2DFUHits(
        fromText text: String,
        catalog: [IntelT2MacModel]
    ) -> [IntelT2USBDFUProbeHit] {
        guard !text.isEmpty else { return [] }

        let byBDID: [String: IntelT2MacModel] = Dictionary(
            catalog.map { ($0.normalizedBDIDHex, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        var seenKeys: Set<String> = []
        var hits: [IntelT2USBDFUProbeHit] = []
        var lastModeHint: AppleSiliconBootState = .dfu

        for rawLine in text.components(separatedBy: .newlines) {
            let lower = rawLine.lowercased()
            if lower.contains("apple mobile device (recovery") || lower.contains("0x1281") {
                lastModeHint = .recovery
            } else if lower.contains("apple mobile device (dfu") || lower.contains("0x1227") {
                lastModeHint = .dfu
            }

            guard rawLine.localizedCaseInsensitiveContains("CPID:") else { continue }
            guard let cpid = extractHexToken(label: "CPID", from: rawLine),
                  cpid.uppercased() == "8012" else {
                // Only Apple T2 (t8012 / CPID:8012) is an Intel T2 Mac!
                continue
            }

            let bdidRaw = extractHexToken(label: "BDID", from: rawLine) ?? ""
            let bdidNorm = bdidRaw.isEmpty ? "" : IntelT2MacModel.normalizeHexByte(bdidRaw)
            let ecidRaw = extractHexToken(label: "ECID", from: rawLine) ?? ""
            let ecidFormatted = ecidRaw.isEmpty ? "UNKNOWN" : "0x\(ecidRaw.uppercased())"

            // SecureROM True DFU (0x1227) ALWAYS carries `SRTG:[iBoot-...]` (SecureROM tag)!
            // Recovery Mode (0x1281) does NOT carry `SRTG:[` and instead reports Recovery / 0x1281.
            let mode: AppleSiliconBootState
            if lower.contains("srtg:[") || lower.contains("apple mobile device (dfu") || lower.contains("0x1227") {
                mode = .dfu
            } else if lower.contains("apple mobile device (recovery") || lower.contains("0x1281") || lower.contains("recovery") {
                mode = .recovery
            } else {
                mode = lastModeHint
            }

            let dedupeECID = ecidRaw.isEmpty ? "UNKNOWN" : ECIDNormalizer.canonicalKey(ecidRaw)
            let dedupeKey = "\(cpid)-\(bdidNorm)-\(dedupeECID)"
            guard !seenKeys.contains(dedupeKey) else { continue }
            seenKeys.insert(dedupeKey)

            let matched = bdidNorm.isEmpty ? nil : byBDID[bdidNorm]
            hits.append(
                IntelT2USBDFUProbeHit(
                    id: dedupeKey,
                    cpidHex: "0x8012",
                    bdidHex: bdidNorm,
                    ecidHex: ecidFormatted,
                    mode: mode,
                    rawSerialString: rawLine.trimmingCharacters(in: .whitespacesAndNewlines),
                    matchedModel: matched
                )
            )
        }

        return hits
    }

    nonisolated private static func extractHexToken(label: String, from line: String) -> String? {
        let pattern = "(?i)\(label):(?:0x)?([0-9A-Fa-f]+)"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let range = Range(match.range(at: 1), in: line) else {
            return nil
        }
        return String(line[range])
    }

    // MARK: - Strict Connected Intel T2 Device Scanner (cfgutil + Native USB Probe)

    nonisolated func scanConnectedT2Devices(catalog: [IntelT2MacModel]) async -> IntelT2ScanResult {
        async let usbProbeTask = probeNativeT2USBDFUDevices(catalog: catalog)
        let cfgPath = AppleSiliconService.findCfgutilPath()

        let byIBridge = Dictionary(catalog.map { ($0.iBridgeIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        let catalogIDs = Set(catalog.map(\.iBridgeIdentifier))

        var scannedDevices: [IntelT2Device] = []
        var ignoredCount = 0
        var errorMsg: String?

        if let cfgPath {
            let listOutput = await Task.detached(priority: .userInitiated) {
                Self.runSyncCommand(executable: cfgPath, arguments: ["--format", "JSON", "list"], timeout: 10)
            }.value

            if listOutput.exitCode == 0 {
                let rawEntries = AppleSiliconService.parseCfgutilListJSON(listOutput.stdout)
                let probeHits = await usbProbeTask
                let probeByECID = Dictionary(
                    probeHits.compactMap { hit -> (String, IntelT2USBDFUProbeHit)? in
                        let norm = Self.normalizeECID(hit.ecidHex)
                        return norm.isEmpty ? nil : (norm, hit)
                    },
                    uniquingKeysWith: { first, _ in first }
                )

                var seenCfgutilCanonicalECIDs = Set<String>()
                for entry in rawEntries {
                    let canonicalEntryECID = Self.normalizeECID(entry.ecid)
                    if !canonicalEntryECID.isEmpty && !seenCfgutilCanonicalECIDs.insert(canonicalEntryECID).inserted {
                        continue
                    }
                    let details = await Task.detached(priority: .userInitiated) {
                        Self.fetchCfgutilDeviceProperties(cfgPath: cfgPath, ecid: entry.ecid)
                    }.value

                    let devType = details["deviceType"] ?? entry.deviceType
                    let devClass = details["deviceClass"] ?? ""
                    let serial = details["serialNumber"] ?? ""

                    // Host MacBook Protection: NEVER allow the running Host Mac
                    if HostMachineProtection.isHostSerial(serial) {
                        ignoredCount += 1
                        continue
                    }

                    guard IntelT2Device.isAllowedIntelT2Mac(
                        deviceType: devType,
                        deviceClass: devClass,
                        catalogIBridgeIDs: catalogIDs
                    ) else {
                        ignoredCount += 1
                        continue
                    }

                    let rawBoot = details["bootedState"] ?? ""
                    let probeMatch = probeByECID[Self.normalizeECID(entry.ecid)]
                    let matched = byIBridge[devType] ?? probeMatch?.matchedModel
                    let bootState = AppleSiliconBootState.parse(rawBoot) != .unknown
                        ? AppleSiliconBootState.parse(rawBoot)
                        : (probeMatch?.mode ?? .dfu)

                    scannedDevices.append(
                        IntelT2Device(
                            ecid: entry.ecid,
                            iBridgeType: devType.isEmpty ? (matched?.iBridgeIdentifier ?? "") : devType,
                            deviceClass: devClass.isEmpty ? "iBridge" : devClass,
                            locationID: entry.locationID,
                            bootState: bootState,
                            rawBootedState: rawBoot,
                            name: entry.name,
                            serialNumber: serial,
                            firmwareVersion: details["firmwareVersion"] ?? "",
                            buildVersion: details["buildVersion"] ?? "",
                            isRestorable: (details["isRestorable"]?.lowercased() ?? "true") != "false",
                            bdidHex: probeMatch?.bdidHex ?? matched?.normalizedBDIDHex,
                            detectedViaNativeUSBOnly: false,
                            matchedModel: matched
                        )
                    )
                }

                // Append any T2 devices visible on USB CPID:8012 that cfgutil missed
                let existingECIDs = Set(scannedDevices.map { Self.normalizeECID($0.ecid) })
                for hit in probeHits {
                    let norm = Self.normalizeECID(hit.ecidHex)
                    if !norm.isEmpty && existingECIDs.contains(norm) { continue }
                    scannedDevices.append(
                        IntelT2Device(
                            ecid: hit.ecidHex,
                            iBridgeType: hit.matchedModel?.iBridgeIdentifier ?? "iBridge2,?",
                            deviceClass: "iBridge",
                            locationID: "",
                            bootState: hit.mode,
                            rawBootedState: hit.mode.rawValue,
                            name: hit.matchedModel?.marketingName ?? "Intel T2 Mac",
                            serialNumber: "",
                            firmwareVersion: "",
                            buildVersion: "",
                            isRestorable: true,
                            bdidHex: hit.bdidHex,
                            detectedViaNativeUSBOnly: true,
                            matchedModel: hit.matchedModel
                        )
                    )
                }

                return IntelT2ScanResult(
                    devices: scannedDevices,
                    usbProbeHits: probeHits,
                    ignoredNonT2Count: ignoredCount,
                    errorMessage: nil
                )
            } else {
                errorMsg = listOutput.stderr.isEmpty ? "cfgutil list exited with code \(listOutput.exitCode)" : listOutput.stderr
            }
        } else {
            errorMsg = "Apple Configurator (cfgutil) not installed — using native USB CPID:8012 detection."
        }

        // Fallback to native USB CPID:8012 probe hits so blank T2 Macs are still visible & identifiable!
        let probeHits = await usbProbeTask
        for hit in probeHits {
            scannedDevices.append(
                IntelT2Device(
                    ecid: hit.ecidHex,
                    iBridgeType: hit.matchedModel?.iBridgeIdentifier ?? "iBridge2,?",
                    deviceClass: "iBridge",
                    locationID: "",
                    bootState: hit.mode,
                    rawBootedState: hit.mode.rawValue,
                    name: hit.matchedModel?.marketingName ?? "Intel T2 Mac",
                    serialNumber: "",
                    firmwareVersion: "",
                    buildVersion: "",
                    isRestorable: true,
                    bdidHex: hit.bdidHex,
                    detectedViaNativeUSBOnly: true,
                    matchedModel: hit.matchedModel
                )
            )
        }

        return IntelT2ScanResult(
            devices: scannedDevices,
            usbProbeHits: probeHits,
            ignoredNonT2Count: ignoredCount,
            errorMessage: errorMsg
        )
    }

    nonisolated static func normalizeECID(_ raw: String) -> String {
        ECIDNormalizer.canonicalKey(raw)
    }

    nonisolated private static func fetchCfgutilDeviceProperties(
        cfgPath: String,
        ecid: String
    ) -> [String: String] {
        let out = Self.runSyncCommand(
            executable: cfgPath,
            arguments: [
                "--ecid", ecid, "--format", "JSON", "get",
                "deviceType", "deviceClass", "bootedState", "serialNumber",
                "firmwareVersion", "buildVersion", "isRestorable"
            ],
            timeout: 8
        )
        guard out.exitCode == 0 else { return [:] }
        return AppleSiliconService.parseCfgutilGetJSON(out.stdout, ecid: ecid) ?? [:]
    }

    // MARK: - Intel T2 DFU Restore & Revive Execution

    nonisolated static func buildCfgutilArguments(
        ecid: String,
        operation: IntelT2OperationKind,
        ipswPath: String?
    ) -> [String] {
        var args = ["--ecid", ecid, "--progress", operation.cfgutilSubcommand]
        if let ipswPath, !ipswPath.isEmpty {
            args.append(contentsOf: ["-I", ipswPath])
        }
        return args
    }

    /// Line-buffered byte accumulator preventing broken lines & split UTF-8 characters across pipe read chunks (M-22).
    private nonisolated struct T2PipeLineBuffer: Sendable {
        private var pending = Data()

        mutating func append(_ chunk: Data) -> [String] {
            guard !chunk.isEmpty else { return [] }
            pending.append(chunk)
            var lines: [String] = []
            var scanStart = pending.startIndex
            while scanStart < pending.endIndex {
                if let delimIdx = pending[scanStart...].firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
                    let slice = pending[scanStart..<delimIdx]
                    if !slice.isEmpty {
                        lines.append(String(decoding: slice, as: UTF8.self))
                    }
                    scanStart = pending.index(after: delimIdx)
                } else {
                    break
                }
            }
            if scanStart > pending.startIndex {
                pending.removeSubrange(pending.startIndex..<scanStart)
            }
            if pending.count > 262_144 {
                lines.append(String(decoding: pending, as: UTF8.self))
                pending.removeAll(keepingCapacity: true)
            }
            return lines
        }

        mutating func flushRemaining() -> [String] {
            guard !pending.isEmpty else { return [] }
            let line = String(decoding: pending, as: UTF8.self)
            pending.removeAll(keepingCapacity: false)
            return line.isEmpty ? [] : [line]
        }
    }

    nonisolated func runT2DFUOperation(
        device: IntelT2Device,
        operation: IntelT2OperationKind,
        ipsw: IPSWImageInfo?,
        dryRun: Bool,
        jobID: UUID,
        drivePath: String? = nil,
        onForensicLogReady: (@Sendable (String, DFUForensicLogSourceStatus) -> Void)? = nil,
        onRawBatch: (@Sendable ([String]) -> Void)? = nil,
        onLine: @escaping @Sendable (String) -> Void,
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async -> (exitCode: Int32, summary: String, diagnosis: DFUErrorDiagnosis?) {
        let cfgPath = AppleSiliconService.findCfgutilPath()
        let args = Self.buildCfgutilArguments(
            ecid: device.ecid,
            operation: operation,
            ipswPath: ipsw?.fileURL.path
        )

        if dryRun {
            let binaryLabel = cfgPath ?? "/Applications/Apple Configurator.app/Contents/MacOS/cfgutil"
            onLine("======================================================================")
            onLine("  [DRY-RUN] Intel T2 \(operation.displayTitle)")
            onLine("  Target : \(device.displayName) (\(device.displaySubtitle))")
            onLine("  IPSW   : \(ipsw?.fileURL.path ?? "Latest signed BridgeOS from Apple")")
            onLine("  Command: \"\(binaryLabel)\" \(args.joined(separator: " "))")
            onLine("======================================================================")
            onProgress(0.40, "[Dry-Run] Checking BridgeOS IPSW & Apple TSS...")
            try? await Task.sleep(for: .milliseconds(300))
            onProgress(1.0, "[Dry-Run] Completed")
            onLine("[DRY-RUN] Complete — zero changes written to \(device.displayName) (handoff cache untouched).")
            return (0, "[Dry-Run] Simulated \(operation.displayTitle) for \(device.displayName).", nil)
        }

        guard let cfgPath else {
            let msg = "Apple Configurator (cfgutil) not found. Install Apple Configurator from the Mac App Store first."
            onLine("[ERROR] \(msg)")
            return (127, msg, Self.diagnoseT2CfgutilError(exitCode: 127, logText: msg))
        }

        let forensicLogger = DFUForensicSessionLogger(
            ecid: device.ecid,
            drivePath: drivePath,
            sessionLabel: "t2-\(operation.cfgutilSubcommand)",
            onBatchEmit: onRawBatch
        )
        onForensicLogReady?(forensicLogger.logFilePath, .cfgutilOnly)

        onLine("======================================================================")
        onLine("  Yes Restore & Backup (v\(AppMetadata.version)) — Intel T2 DFU Engine")
        onLine("  Developed by Muhammad Muzammal Ashraf")
        onLine("======================================================================")
        onLine("[INFO] Operation : \(operation.displayTitle)")
        onLine("[INFO] Target    : \(device.displayName) (\(device.displaySubtitle))")
        onLine("[INFO] State     : \(device.bootState.rawValue)")
        onLine("[INFO] BridgeOS  : \(ipsw?.fileURL.path ?? "Latest signed BridgeOS from Apple")")
        onLine("[INFO] Forensic  : \(forensicLogger.logFilePath)")
        onLine("[INFO] Launching : \(cfgPath) \(args.joined(separator: " "))")
        forensicLogger.append(
            "Operation=t2-\(operation.cfgutilSubcommand) Target=\(device.iBridgeType) BDID=\(device.bdidHex ?? "") State=\(device.bootState.rawValue) IPSW=\(ipsw?.fileURL.path ?? "AppleCDN")",
            tag: .guardEvent
        )
        onProgress(0.05, "Connecting to Intel T2 Security Chip in \(device.bootState.rawValue)...")

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: cfgPath)
        proc.arguments = args
        proc.standardInput = FileHandle.nullDevice

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        let restoreStartedAt = Date()
        // M-15: Revive only transfers partial firmware; do not anchor byte scaling to full IPSW size.
        let expectedIPSWBytes: UInt64? = (operation == .dfuRevive)
            ? nil
            : ipsw.map { UInt64(max(0, $0.sizeBytes)) }
        let stateLock = OSAllocatedUnfairLock(
            initialState: (
                progress: 0.05,
                stepIndex: 0,
                stepTotal: 4,
                lastStep: "Connecting to T2 Security Chip...",
                allLogs: [String](),
                formatter: AppleSiliconService.CfgutilLogFormatter(),
                amRestoreParser: AMRestoreLiveLogParser(
                    targetKind: .intelT2BridgeOS,
                    isRevive: operation == .dfuRevive
                ),
                unifiedParser: DeviceServiceUnifiedLogParser(
                    targetKind: .intelT2BridgeOS,
                    isRevive: operation == .dfuRevive,
                    expectedPayloadBytes: expectedIPSWBytes
                ),
                liveAMRestoreActive: false,
                liveUnifiedActive: false,
                forensicSourceStatus: DFUForensicLogSourceStatus.cfgutilOnly,
                lastANRILoggedBytes: UInt64(0),
                lastANRILoggedAt: Date.distantPast,
                lastTelemetryAt: restoreStartedAt
            )
        )

        let stdoutLineBuf = OSAllocatedUnfairLock(initialState: T2PipeLineBuffer())
        let stderrLineBuf = OSAllocatedUnfairLock(initialState: T2PipeLineBuffer())

        let handleAMRestoreLine: @Sendable (String) -> Void = { rawLine in
            forensicLogger.append(rawLine, tag: .amRestore)
            let update: AMRestoreProgressUpdate? = stateLock.withLock { st in
                st.lastTelemetryAt = Date()
                guard let parsed = st.amRestoreParser.consume(rawLine) else { return nil }
                st.liveAMRestoreActive = true
                let monotonic = max(st.progress, parsed.progress)
                st.progress = monotonic
                st.lastStep = parsed.stepLabel
                return AMRestoreProgressUpdate(
                    progress: monotonic,
                    stepLabel: parsed.stepLabel,
                    stageIndex: parsed.stageIndex,
                    consoleLine: parsed.consoleLine
                )
            }
            if let update {
                if let line = update.consoleLine {
                    onLine(line)
                }
                onProgress(update.progress, update.stepLabel)
            }
        }

        let handleRawUnifiedLine: @Sendable (String) -> Void = { rawLine in
            forensicLogger.append(rawLine, tag: .unified)
            let upgraded: DFUForensicLogSourceStatus? = stateLock.withLock { st in
                if st.forensicSourceStatus == .cfgutilOnly {
                    st.forensicSourceStatus = .unifiedLogFallback
                    return .unifiedLogFallback
                }
                return nil
            }
            if let upgraded {
                onForensicLogReady?(forensicLogger.logFilePath, upgraded)
            }
        }

        let handleUnifiedLogLine: @Sendable (String) -> Void = { rawLine in
            let update: AMRestoreProgressUpdate? = stateLock.withLock { st in
                guard let parsed = st.unifiedParser.consumeLogLine(rawLine) else { return nil }
                guard !st.liveAMRestoreActive else { return nil }
                st.liveUnifiedActive = true
                st.lastTelemetryAt = Date()
                let monotonic = max(st.progress, parsed.progress)
                st.progress = monotonic
                st.lastStep = parsed.stepLabel
                return AMRestoreProgressUpdate(
                    progress: monotonic,
                    stepLabel: parsed.stepLabel,
                    stageIndex: parsed.stageIndex,
                    consoleLine: parsed.consoleLine
                )
            }
            if let update {
                if let line = update.consoleLine {
                    onLine(line)
                }
                onProgress(update.progress, update.stepLabel)
            }
        }

        let handleInterfaceSample: @Sendable (String, UInt64, TimeInterval) -> Void = { iface, txBytes, elapsed in
            let shouldLogANRI: Bool = stateLock.withLock { st in
                let now = Date()
                let deltaBytes = txBytes >= st.lastANRILoggedBytes ? (txBytes - st.lastANRILoggedBytes) : txBytes
                if deltaBytes >= 25_000_000 || now.timeIntervalSince(st.lastANRILoggedAt) >= 5.0 {
                    st.lastANRILoggedBytes = txBytes
                    st.lastANRILoggedAt = now
                    return true
                }
                return false
            }
            if shouldLogANRI {
                forensicLogger.append(
                    "\(iface) tx=\(DeviceServiceUnifiedLogParser.formatGB(txBytes)) (\(txBytes) bytes) t=+\(String(format: "%.1f", elapsed))s",
                    tag: .anri
                )
            }

            let update: AMRestoreProgressUpdate? = stateLock.withLock { st in
                guard !st.liveAMRestoreActive else { return nil }
                guard let parsed = st.unifiedParser.consumeInterfaceSample(
                    interfaceName: iface,
                    txBytes: txBytes,
                    sampleTime: elapsed
                ) else { return nil }
                st.liveUnifiedActive = true
                st.lastTelemetryAt = Date()
                let monotonic = max(st.progress, parsed.progress)
                st.progress = monotonic
                st.lastStep = parsed.stepLabel
                return AMRestoreProgressUpdate(
                    progress: monotonic,
                    stepLabel: parsed.stepLabel,
                    stageIndex: parsed.stageIndex,
                    consoleLine: parsed.consoleLine
                )
            }
            if let update {
                if let line = update.consoleLine {
                    onLine(line)
                }
                onProgress(update.progress, update.stepLabel)
            }
        }

        let liveTailer = AMRestoreLiveLogTailer(
            ecid: device.ecid,
            targetKind: .intelT2BridgeOS,
            startedAt: restoreStartedAt,
            onAttachedPath: { path in
                stateLock.withLock { st in
                    st.forensicSourceStatus = .hostLogUnredacted
                }
                onForensicLogReady?(forensicLogger.logFilePath, .hostLogUnredacted)
                forensicLogger.append("Attached unredacted BridgeOS AMRestore stream: \(path)", tag: .guardEvent)
                onLine("[LIVE] Attached to Apple BridgeOS telemetry stream: \((path as NSString).lastPathComponent)")
            },
            onRawLogLine: handleAMRestoreLine
        )

        let unifiedMonitor = DeviceServiceLiveMonitor(
            targetECID: device.ecid,
            startedAt: restoreStartedAt,
            onLogLine: handleUnifiedLogLine,
            onInterfaceSample: handleInterfaceSample,
            onRawUnifiedLine: handleRawUnifiedLine
        )

        let processCfgutilLine: @Sendable (String) -> Void = { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            forensicLogger.append(trimmed, tag: .cfgutil)
            let parsed = AppleSiliconService.parseCfgutilProgressLine(trimmed)
            let stepMeta = AppleSiliconService.parseCfgutilStepFraction(from: trimmed)

            let formatted: String? = stateLock.withLock { st in
                st.lastTelemetryAt = Date()
                st.allLogs.append(trimmed)
                if st.allLogs.count > 400 {
                    st.allLogs.removeFirst(st.allLogs.count - 400)
                }
                return st.formatter.consume(trimmed)
            }
            if let formatted {
                onLine(formatted)
            }

            let progressUpdate: (Double, String)? = stateLock.withLock { st in
                if let stepMeta {
                    st.stepIndex = stepMeta.current
                    st.stepTotal = max(1, stepMeta.total)
                }
                if st.liveAMRestoreActive || st.liveUnifiedActive {
                    return nil
                }
                var changed = false
                if let step = parsed.step, !step.isEmpty {
                    st.lastStep = step
                    changed = true
                }
                if let frac = parsed.progress {
                    let overall = AppleSiliconService.mapCfgutilOverallProgress(
                        stepIndex: st.stepIndex,
                        stepTotal: st.stepTotal,
                        stepFraction: frac
                    )
                    let clamped = min(0.98, max(st.progress, overall))
                    if abs(clamped - st.progress) >= 0.005 {
                        st.progress = clamped
                        changed = true
                    }
                }
                return changed ? (st.progress, st.lastStep) : nil
            }
            if let progressUpdate {
                onProgress(progressUpdate.0, progressUpdate.1)
            }
        }

        let outRead = stdoutPipe.fileHandleForReading
        let errRead = stderrPipe.fileHandleForReading
        let outWrite = stdoutPipe.fileHandleForWriting
        let errWrite = stderrPipe.fileHandleForWriting

        outRead.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty {
                h.readabilityHandler = nil
                let trailing = stdoutLineBuf.withLock { $0.flushRemaining() }
                for line in trailing { processCfgutilLine(line) }
                return
            }
            let lines = stdoutLineBuf.withLock { $0.append(d) }
            for line in lines { processCfgutilLine(line) }
        }
        errRead.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty {
                h.readabilityHandler = nil
                let trailing = stderrLineBuf.withLock { $0.flushRemaining() }
                for line in trailing { processCfgutilLine(line) }
                return
            }
            let lines = stderrLineBuf.withLock { $0.append(d) }
            for line in lines { processCfgutilLine(line) }
        }

        let launchOutcome: Result<Int32, Error> = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let resumed = OSAllocatedUnfairLock(initialState: false)
                let heartbeatBox = OSAllocatedUnfairLock(initialState: Task<Void, Never>?.none)

                let resumeOnce: @Sendable (Result<Int32, Error>) -> Void = { result in
                    let shouldResume = resumed.withLock { already -> Bool in
                        if already { return false }
                        already = true
                        return true
                    }
                    if shouldResume {
                        continuation.resume(returning: result)
                    }
                }

                proc.terminationHandler = { [processRegistry = self.processRegistry] finishedProc in
                    heartbeatBox.withLock { $0?.cancel(); $0 = nil }
                    unifiedMonitor.stop()
                    liveTailer.stop()
                    processRegistry.unregister(for: jobID)

                    outRead.readabilityHandler = nil
                    errRead.readabilityHandler = nil

                    let drainGroup = DispatchGroup()
                    drainGroup.enter()
                    DispatchQueue.global(qos: .utility).async {
                        if let trailingOut = try? outRead.readToEnd(), !trailingOut.isEmpty {
                            let lines = stdoutLineBuf.withLock { $0.append(trailingOut) }
                            for line in lines { processCfgutilLine(line) }
                        }
                        for line in stdoutLineBuf.withLock({ $0.flushRemaining() }) { processCfgutilLine(line) }
                        try? outRead.close()
                        drainGroup.leave()
                    }
                    drainGroup.enter()
                    DispatchQueue.global(qos: .utility).async {
                        if let trailingErr = try? errRead.readToEnd(), !trailingErr.isEmpty {
                            let lines = stderrLineBuf.withLock { $0.append(trailingErr) }
                            for line in lines { processCfgutilLine(line) }
                        }
                        for line in stderrLineBuf.withLock({ $0.flushRemaining() }) { processCfgutilLine(line) }
                        try? errRead.close()
                        drainGroup.leave()
                    }
                    _ = drainGroup.wait(timeout: .now() + 2.0)
                    try? outRead.close()
                    try? errRead.close()

                    resumeOnce(.success(finishedProc.terminationStatus))
                }

                do {
                    try proc.run()
                    try? outWrite.close()
                    try? errWrite.close()
                    self.processRegistry.register(proc, for: jobID)
                    liveTailer.start()
                    unifiedMonitor.start()
                    let runningPID = proc.processIdentifier
                    let hbTask = Task.detached(priority: .utility) {
                        while !Task.isCancelled && proc.isRunning {
                            try? await Task.sleep(for: .seconds(30))
                            if Task.isCancelled || !proc.isRunning { break }
                            let silentInfo: (Double, String, Int, UInt64)? = stateLock.withLock { st in
                                let silentSec = Int(Date().timeIntervalSince(st.lastTelemetryAt))
                                guard silentSec >= 45 else { return nil }
                                let totalSec = Int(Date().timeIntervalSince(restoreStartedAt))
                                return (st.progress, st.lastStep, totalSec, st.unifiedParser.lastBytesTransferred)
                            }
                            if let (prog, stepLabel, totalSec, sentBytes) = silentInfo {
                                let mins = totalSec / 60
                                let secs = totalSec % 60
                                let xferSuffix = sentBytes > 5_000_000
                                    ? " • \(DeviceServiceUnifiedLogParser.formatGB(sentBytes)) sent over USB-C"
                                    : ""
                                let hb = String(format: "[HEARTBEAT] BridgeOS DFU active (cfgutil PID %d • %dm %02ds elapsed%@) — %@", runningPID, mins, secs, xferSuffix, stepLabel)
                                forensicLogger.append(hb, tag: .guardEvent)
                                onLine(hb)
                                onProgress(prog, stepLabel)
                            }
                        }
                    }
                    heartbeatBox.withLock { $0 = hbTask }
                    if Task.isCancelled && proc.isRunning {
                        _ = self.processRegistry.cancel(id: jobID)
                    }
                } catch {
                    heartbeatBox.withLock { $0?.cancel(); $0 = nil }
                    unifiedMonitor.stop()
                    liveTailer.stop()
                    outRead.readabilityHandler = nil
                    errRead.readabilityHandler = nil
                    try? outWrite.close()
                    try? errWrite.close()
                    try? outRead.close()
                    try? errRead.close()
                    self.processRegistry.unregister(for: jobID)
                    resumeOnce(.failure(error))
                }
            }
        } onCancel: {
            _ = self.processRegistry.cancel(id: jobID)
        }

        let rc: Int32
        switch launchOutcome {
        case .success(let code):
            rc = code
        case .failure(let error):
            let msg = "Failed to launch cfgutil: \(error.localizedDescription)"
            forensicLogger.append(msg, tag: .guardEvent)
            forensicLogger.flush()
            forensicLogger.close()
            onLine("[ERROR] \(msg)")
            return (1, msg, Self.diagnoseT2CfgutilError(exitCode: 1, logText: msg))
        }

        forensicLogger.append("T2 cfgutil exited with code \(rc)", tag: .guardEvent)
        forensicLogger.flush()
        let fullEvidence = forensicLogger.buildFullEvidenceSnapshot()
        forensicLogger.close()

        let snapshot = stateLock.withLock { st in
            (
                progress: st.progress,
                sawRestoreOSDisconnect: st.unifiedParser.sawRestoreOSDisconnect,
                sawBootedOSConnect: st.unifiedParser.sawBootedOSConnect
            )
        }

        if rc == 0 {
            onProgress(1.0, "BridgeOS Complete")
            onLine("[DONE] Intel T2 \(operation.displayTitle) succeeded on \(device.displayName).")
            if operation == .dfuRestore {
                onLine("[NEXT STEP] T2 BridgeOS is restored & SSD is cleanly wiped. Hold 'T' at power-on to enter Target Disk Mode and restore macOS in 2–4 minutes — your exact model (\(device.matchedModel?.macModelIdentifier ?? device.iBridgeType)) is pre-loaded!")
            }
            if let model = device.matchedModel {
                RecentT2DFUHandoffStore.shared.record(
                    RecentT2DFUHandoffRecord(
                        macModelIdentifier: model.macModelIdentifier,
                        iBridgeIdentifier: model.iBridgeIdentifier,
                        marketingName: model.marketingName,
                        aNumber: model.aNumber,
                        ecid: device.ecid,
                        sourceLabel: "Intel T2 DFU Restore",
                        recordedAt: Date()
                    )
                )
            }
            return (0, "Intel T2 \(operation.displayTitle) completed on \(device.displayName).", nil)
        }

        let diag = Self.diagnoseT2CfgutilError(
            exitCode: rc,
            logText: fullEvidence,
            reachedStep4AtPercent: snapshot.progress,
            sawRestoreOSDisconnect: snapshot.sawRestoreOSDisconnect,
            sawBootedOSConnect: snapshot.sawBootedOSConnect
        )
        onLine("[ERROR] T2 DFU operation exited with code \(rc).")
        if let diag {
            onLine("[DIAGNOSIS] \(diag.code): \(diag.title) — \(diag.cause)")
        }
        return (rc, diag?.title ?? "T2 DFU operation failed (exit \(rc)).", diag)
    }

    nonisolated func cancelJob(id: UUID) {
        _ = processRegistry.cancel(id: id)
    }

    nonisolated static func diagnoseT2CfgutilError(
        exitCode: Int32,
        logText: String,
        reachedStep4AtPercent: Double? = nil,
        sawRestoreOSDisconnect: Bool = false,
        sawBootedOSConnect: Bool = false
    ) -> DFUErrorDiagnosis? {
        DFUForensicFaultAnalyzer.diagnose(
            exitCode: exitCode,
            fullEvidenceLog: logText,
            reachedStep4AtPercent: reachedStep4AtPercent,
            sawRestoreOSDisconnect: sawRestoreOSDisconnect,
            sawBootedOSConnect: sawBootedOSConnect
        )
    }

    // MARK: - Sync Subprocess Helper

    private struct SyncCommandResult: Sendable {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    nonisolated private static func runSyncCommand(
        executable: String,
        arguments: [String],
        timeout: TimeInterval
    ) -> SyncCommandResult {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        let outLock = OSAllocatedUnfairLock(initialState: Data())
        let errLock = OSAllocatedUnfairLock(initialState: Data())

        do {
            try proc.run()
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForWriting.close()
        } catch {
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForWriting.close()
            try? outPipe.fileHandleForReading.close()
            try? errPipe.fileHandleForReading.close()
            return SyncCommandResult(exitCode: 127, stdout: "", stderr: error.localizedDescription)
        }

        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            let d = (try? outPipe.fileHandleForReading.readToEnd()) ?? Data()
            try? outPipe.fileHandleForReading.close()
            outLock.withLock { $0 = d }
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            let d = (try? errPipe.fileHandleForReading.readToEnd()) ?? Data()
            try? errPipe.fileHandleForReading.close()
            errLock.withLock { $0 = d }
            group.leave()
        }

        let deadline = Date().addingTimeInterval(timeout)
        while proc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if proc.isRunning {
            proc.terminate()
            Thread.sleep(forTimeInterval: 0.1)
            if proc.isRunning {
                kill(proc.processIdentifier, SIGKILL)
            }
        }
        proc.waitUntilExit()
        _ = group.wait(timeout: .now() + 1.0)

        let outStr = String(data: outLock.withLock { $0 }, encoding: .utf8) ?? ""
        let errStr = String(data: errLock.withLock { $0 }, encoding: .utf8) ?? ""
        return SyncCommandResult(exitCode: proc.terminationStatus, stdout: outStr, stderr: errStr)
    }
}
