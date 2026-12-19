//
//  TargetDiskRestoreView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import SwiftUI

struct TargetDiskRestoreView: View {
    @Bindable var controller: AppController

    // TDM Disk multi-selection & Mixed-Model Per-Disk Assignment
    @State private var selectedDiskIDs: Set<String> = []
    @State private var perDiskModelIDs: [String: String] = [:]
    @State private var perDiskOverrideImageIDs: [String: String] = [:]
    @State private var manuallyEditedModelDiskIDs: Set<String> = []
    @State private var knownAutoHandledDiskIDs: Set<String> = []
    @AppStorage("YesRestoreBackup.AutoSelectTDMDisks") private var autoSelectNewTDMDisks: Bool = true

    // Default model / fallback image selection
    @State private var selectedModelID: String = "MacBookPro16,1"
    @State private var useManualImageOverride: Bool = false
    @State private var manualImageID: String?
    @State private var modelSearchText: String = ""

    // Restore Options & QC Metadata
    @State private var serialInput: String = ""
    @State private var notesInput: String = ""
    @State private var forceCompleteSecurityErase: Bool = false
    @State private var verifyChecksumAfterRestore: Bool = false
    @State private var autoEjectWhenFinished: Bool = true
    @State private var renameToMacintoshHD: Bool = true
    @State private var showingEraseConfirmation: Bool = false
    @State private var showingSysprepConfirmation: Bool = false
    @State private var showingRepairBootConfirmation: Bool = false
    @State private var pendingCancelTDMJob: ParallelJobState?

    // Collapsible TDM Quick Guide & Live Activity auto-scroll
    @State private var isTDMGuideExpanded: Bool = true
    @State private var didInitializeGuideState: Bool = false
    @State private var liveTrackerScrollTrigger: Int = 0
    @State private var serialDecodeBanner: String?

    private var selectedDisks: [ConnectedDiskInfo] {
        controller.externalConnectedDisks.filter {
            selectedDiskIDs.contains($0.id)
            && $0.isTDMTargetAllowed
            && !controller.runningTargetDiskIDs.contains($0.id)
        }
    }

    private var eligibleIdleDisks: [ConnectedDiskInfo] {
        controller.tdmCandidateDisks.filter { !controller.runningTargetDiskIDs.contains($0.id) }
    }

    private var hasLockedDiskSelected: Bool {
        selectedDisks.contains(where: \.isFileVaultLocked)
    }

    private var selectedModel: IntelMacModel? {
        controller.intelModels.first { $0.modelIdentifier == selectedModelID }
    }

    private var filteredModels: [IntelMacModel] {
        guard !modelSearchText.isEmpty else { return controller.intelModels }
        return IntelTDMModelDetector.lookupModels(query: modelSearchText, in: controller.intelModels)
    }

    private var globalResolvedImage: OSImageItem? {
        if useManualImageOverride, let manualImageID {
            return controller.images.first { $0.id == manualImageID }
        }
        guard let selectedModel else { return nil }
        return controller.bestImage(for: selectedModel)
    }

    private func assignedModel(for disk: ConnectedDiskInfo) -> IntelMacModel? {
        let modelID = perDiskModelIDs[disk.id] ?? selectedModelID
        return controller.intelModels.first { $0.modelIdentifier == modelID } ?? selectedModel
    }

    private func resolvedImageMatch(for disk: ConnectedDiskInfo) -> ResolvedImageMatch? {
        if let perDiskImgID = perDiskOverrideImageIDs[disk.id],
           !perDiskImgID.isEmpty,
           let perDiskImg = controller.images.first(where: { $0.id == perDiskImgID }) {
            return ResolvedImageMatch(image: perDiskImg, quality: .customOverride)
        }
        if useManualImageOverride, let manualImageID,
           let globalManual = controller.images.first(where: { $0.id == manualImageID }) {
            return ResolvedImageMatch(image: globalManual, quality: .customOverride)
        }
        guard let model = assignedModel(for: disk) else { return nil }
        return controller.bestImageMatch(for: model)
    }

    private func resolvedImage(for disk: ConnectedDiskInfo) -> OSImageItem? {
        resolvedImageMatch(for: disk)?.image
    }

    private func isCapacityTooSmall(disk: ConnectedDiskInfo, image: OSImageItem?) -> Bool {
        guard let image, disk.sizeBytes > 0, image.sizeBytes > 0 else { return false }
        return image.sizeBytes > disk.sizeBytes
    }

    private func needsAmbiguousOSConfirmation(for disk: ConnectedDiskInfo) -> Bool {
        disk.requiresModelConfirmation && !manuallyEditedModelDiskIDs.contains(disk.id)
    }

    private func incompatibilityStatus(for disk: ConnectedDiskInfo) -> ModelImageCompatibilityStatus {
        guard let model = assignedModel(for: disk),
              let image = resolvedImage(for: disk) else {
            return .compatible
        }
        return controller.compatibilityStatus(for: image, on: model)
    }

    private var hasAnyAmbiguousUnconfirmedDisk: Bool {
        selectedDisks.contains { needsAmbiguousOSConfirmation(for: $0) }
    }

    private var hasAnyIncompatibleOSWarning: Bool {
        selectedDisks.contains { incompatibilityStatus(for: $0).isIncompatible }
    }

    private var allSelectedDisksReady: Bool {
        guard !selectedDisks.isEmpty else { return false }
        for disk in selectedDisks {
            if needsAmbiguousOSConfirmation(for: disk) { return false }
            guard let img = resolvedImage(for: disk) else { return false }
            if isCapacityTooSmall(disk: disk, image: img) { return false }
            if incompatibilityStatus(for: disk).isIncompatible { return false }
        }
        return true
    }

    private var hasCapacityWarning: Bool {
        selectedDisks.contains { disk in
            isCapacityTooSmall(disk: disk, image: resolvedImage(for: disk))
        }
    }

    private var hasAnyT2Selected: Bool {
        selectedDisks.contains { assignedModel(for: $0)?.hasT2 == true }
            || (selectedDisks.isEmpty && selectedModel?.hasT2 == true)
    }

    private var activeOrRecentTDMJobs: [ParallelJobState] {
        controller.jobs
            .filter {
                ($0.category == .tdmRestore && !$0.title.hasPrefix("Bootable External Drive"))
                || $0.title.hasPrefix("Repair Intel Boot")
            }
            .reversed()
    }

    private var hasRunningTDMJob: Bool {
        activeOrRecentTDMJobs.contains(where: \.isRunning)
    }

    var body: some View {
        bodyWithPrimaryAlerts
            .alert("Repair Intel Boot (Embed apfs.efi + Bless Preboot)", isPresented: $showingRepairBootConfirmation) {
                Button("Cancel", role: .cancel) {}
                Button(repairBootConfirmButtonTitle, action: startConfirmedRepairBoot)
            } message: {
                Text(repairBootConfirmationMessage)
            }
            .alert(
                "Abort Active Target Disk Mode Restore?",
                isPresented: Binding(
                    get: { pendingCancelTDMJob != nil },
                    set: { if !$0 { pendingCancelTDMJob = nil } }
                ),
                presenting: pendingCancelTDMJob
            ) { job in
                Button("Keep Running (Recommended)", role: .cancel) { pendingCancelTDMJob = nil }
                Button("Force Cancel Job", role: .destructive) {
                    let id = job.id
                    pendingCancelTDMJob = nil
                    Task { await controller.cancelJob(id: id) }
                }
            } message: { job in
                Text("\(job.title) is currently running (\(Int(job.progress * 100))%). Aborting mid-restore will leave the target SSD partially written and unbootable until restored again.")
            }
    }

    private var bodyWithPrimaryAlerts: some View {
        bodyWithRescueObservers
            .toolbar { toolbarContent }
            .alert(eraseAlertTitle, isPresented: $showingEraseConfirmation) {
                Button("Cancel", role: .cancel) {}
                Button(eraseConfirmButtonTitle, role: .destructive, action: startConfirmedTDMRestore)
            } message: {
                Text(confirmationAlertMessage)
            }
            .alert("Clean User Data & Sysprep to 'Hello' Screen", isPresented: $showingSysprepConfirmation) {
                Button("Cancel", role: .cancel) {}
                Button(sysprepConfirmButtonTitle, role: .destructive, action: startConfirmedSysprep)
            } message: {
                Text(sysprepConfirmationMessage)
            }
    }

    private var bodyWithRescueObservers: some View {
        bodyWithDataObservers
            .onChange(of: selectedDiskIDs) { _, _ in
                if serialInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    serialDecodeBanner = nil
                }
            }
            .onChange(of: controller.rescuePreselectedDiskID) { _, newDiskID in
                applyRescuePreselection(diskID: newDiskID, modelID: controller.rescuePreselectedModelID)
            }
            .onChange(of: controller.rescuePreselectedModelID) { _, newModelID in
                applyRescuePreselection(diskID: controller.rescuePreselectedDiskID, modelID: newModelID)
            }
    }

    private var bodyWithDataObservers: some View {
        mainScrollView
            .navigationTitle("Target Disk Mode Restore (Intel)")
            .onAppear(perform: handleViewAppear)
            .onChange(of: controller.connectedDisks) { _, newDisks in
                handleConnectedDisksChange(newDisks)
            }
            .onChange(of: controller.images) { _, newImages in
                handleImagesChange(newImages)
            }
            .onChange(of: modelSearchText) { _, newQuery in
                handleModelSearchChange(newQuery)
            }
            .onChange(of: serialInput) { _, newSerial in
                handleSerialInputChange(newSerial)
            }
    }

    private var mainScrollView: some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    instructionsBanner
                        .id("tdmLiveTrackerTop")
                    internetRecoveryRescueBanner
                    if !activeOrRecentTDMJobs.isEmpty {
                        liveRestoreActivityHero(scrollProxy: scrollProxy)
                    }
                    #if arch(arm64)
                    appleSiliconHostBanner
                    #endif
                    tdmQuickGuideSection
                    diskSelectionSection
                    modelAndImageSection
                    restoreOptionsAndQCSection
                    actionRow
                    if activeOrRecentTDMJobs.count > 1 {
                        parallelQueueSection
                    }
                    LiveConsoleView(controller: controller)
                        .id("tdmLiveConsoleBottom")
                }
                .padding(20)
            }
            .onChange(of: liveTrackerScrollTrigger) { _, _ in
                withAnimation(.easeInOut(duration: 0.25)) {
                    scrollProxy.scrollTo("tdmLiveTrackerTop", anchor: .top)
                }
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup {
            Button {
                controller.dryRunMode.toggle()
            } label: {
                Label(
                    controller.dryRunMode ? "Dry-Run: ON" : "Dry-Run: OFF",
                    systemImage: controller.dryRunMode ? "shield.checkered" : "shield.lefthalf.filled"
                )
            }
            .tint(controller.dryRunMode ? .orange : .secondary)
            .help("Simulates restore commands without erasing target disks.")

            Button {
                Task { await controller.refreshDisks() }
            } label: {
                Label("Rescan Disks", systemImage: "arrow.clockwise")
            }
        }
    }

    private var eraseAlertTitle: String {
        (hasLockedDiskSelected || forceCompleteSecurityErase)
            ? "Locked SSD — Confirm Complete Security Erase & Restore"
            : "Confirm Destructive Erase & Restore"
    }

    private var eraseConfirmButtonTitle: String {
        let count = selectedDisks.count
        if controller.dryRunMode {
            return "Run Dry-Run Simulation (\(count))"
        }
        if hasLockedDiskSelected || forceCompleteSecurityErase {
            return "Complete Security Erase & Restore (\(count))"
        }
        return count == 1 ? "Erase & Restore Now" : "Erase & Restore \(count) Macs"
    }

    private var sysprepConfirmButtonTitle: String {
        let count = selectedDisks.count
        if controller.dryRunMode {
            return "Simulate Clean Sysprep (\(count))"
        }
        return count == 1 ? "Clean User Data & Sysprep (Now)" : "Clean User Data & Sysprep (\(count) Macs)"
    }

    private var repairBootConfirmButtonTitle: String {
        let count = selectedDisks.count
        if controller.dryRunMode {
            return "Simulate Intel Boot Repair (\(count))"
        }
        return count == 1 ? "Repair Boot Now (5s)" : "Repair Boot Now (\(count) Macs)"
    }

    private func handleViewAppear() {
        if !didInitializeGuideState {
            didInitializeGuideState = true
            isTDMGuideExpanded = controller.tdmCandidateDisks.isEmpty
        }
        applyAutomaticTDMDetection(for: controller.externalConnectedDisks)
        applyRescuePreselection(diskID: controller.rescuePreselectedDiskID, modelID: controller.rescuePreselectedModelID)
    }

    private func applyRescuePreselection(diskID: String?, modelID: String?) {
        guard let diskID,
              let disk = controller.externalConnectedDisks.first(where: { $0.id == diskID && $0.isTDMTargetAllowed }) else {
            return
        }
        selectedDiskIDs.insert(disk.id)
        if let modelID, !modelID.isEmpty,
           controller.intelModels.contains(where: { $0.modelIdentifier == modelID }) {
            perDiskModelIDs[disk.id] = modelID
            manuallyEditedModelDiskIDs.insert(disk.id)
            selectedModelID = modelID
        }
    }

    private func handleConnectedDisksChange(_ newDisks: [ConnectedDiskInfo]) {
        let validIDs = Set(newDisks.filter { $0.isTDMTargetAllowed && !controller.runningTargetDiskIDs.contains($0.id) }.map(\.id))
        selectedDiskIDs.formIntersection(validIDs)
        perDiskModelIDs = perDiskModelIDs.filter { validIDs.contains($0.key) }
        perDiskOverrideImageIDs = perDiskOverrideImageIDs.filter { validIDs.contains($0.key) }
        manuallyEditedModelDiskIDs.formIntersection(validIDs)
        knownAutoHandledDiskIDs.formIntersection(validIDs)
        applyAutomaticTDMDetection(for: controller.externalConnectedDisks)
    }

    private func handleImagesChange(_ newImages: [OSImageItem]) {
        let validImageIDs = Set(newImages.map(\.id))
        if let manualID = manualImageID, !validImageIDs.contains(manualID) {
            manualImageID = nil
        }
        perDiskOverrideImageIDs = perDiskOverrideImageIDs.filter { $0.value.isEmpty || validImageIDs.contains($0.value) }
    }

    private func handleModelSearchChange(_ newQuery: String) {
        if !filteredModels.contains(where: { $0.modelIdentifier == selectedModelID }),
           let first = filteredModels.first {
            selectedModelID = first.modelIdentifier
        }
        let trimmed = newQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, filteredModels.count == 1, let exact = filteredModels.first {
            selectedModelID = exact.modelIdentifier
            for disk in selectedDisks where disk.detectedModelHint == nil {
                perDiskModelIDs[disk.id] = exact.modelIdentifier
                manuallyEditedModelDiskIDs.insert(disk.id)
                controller.rememberConfirmedTDMModel(exact.modelIdentifier, for: disk)
            }
        }
    }

    private func handleSerialInputChange(_ rawSerial: String) {
        let trimmed = rawSerial.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard trimmed.count == 12,
              IntelSerialModelDecoder.extractIntelEEEECode(from: trimmed) != nil else {
            if trimmed.isEmpty {
                serialDecodeBanner = nil
            }
            return
        }
        Task {
            guard let hit = await controller.decodeIntelSerialToModel(trimmed) else { return }
            guard serialInput.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == trimmed else { return }
            selectedModelID = hit.modelID
            let aNum = IntelTDMModelDetector.aNumber(forModelIdentifier: hit.modelID) ?? ""
            let aSuffix = aNum.isEmpty ? "" : " (\(aNum))"
            serialDecodeBanner = "Auto-decoded from Serial: \(hit.modelID)\(aSuffix) • \(hit.source)"
            for disk in selectedDisks where disk.detectedModelHint == nil {
                perDiskModelIDs[disk.id] = hit.modelID
                manuallyEditedModelDiskIDs.insert(disk.id)
                controller.rememberConfirmedTDMModel(hit.modelID, for: disk, serial: trimmed)
            }
        }
    }

    private func startConfirmedTDMRestore() {
        let assignments = buildTargetAssignments()
        let options = TDMRestoreOptions(
            verifyChecksum: verifyChecksumAfterRestore,
            autoEject: autoEjectWhenFinished,
            renameToMacintoshHD: renameToMacintoshHD,
            notes: notesInput
        )
        selectedDiskIDs.removeAll()
        perDiskModelIDs.removeAll()
        perDiskOverrideImageIDs.removeAll()
        serialInput = ""
        notesInput = ""
        liveTrackerScrollTrigger += 1
        Task {
            await controller.runParallelTDMRestores(
                assignments: assignments,
                options: options
            )
        }
    }

    private func startConfirmedSysprep() {
        let targets = selectedDisks
        let ejectAfter = autoEjectWhenFinished
        selectedDiskIDs.removeAll()
        perDiskModelIDs.removeAll()
        perDiskOverrideImageIDs.removeAll()
        liveTrackerScrollTrigger += 1
        Task {
            await controller.runTargetDiskSysprep(
                disks: targets,
                autoEject: ejectAfter
            )
        }
    }

    private func startConfirmedRepairBoot() {
        let targets = selectedDisks
        let ejectAfter = autoEjectWhenFinished
        selectedDiskIDs.removeAll()
        perDiskModelIDs.removeAll()
        perDiskOverrideImageIDs.removeAll()
        liveTrackerScrollTrigger += 1
        Task {
            for disk in targets {
                await controller.repairIntelBoot(disk: disk, autoEject: ejectAfter)
            }
        }
    }

    private func buildTargetAssignments() -> [TDMTargetAssignment] {
        let singleSerial = selectedDisks.count == 1 ? serialInput : nil
        return selectedDisks.map { disk in
            let model = assignedModel(for: disk)
            let explicitOverride: OSImageItem? = {
                if let perDiskImgID = perDiskOverrideImageIDs[disk.id],
                   !perDiskImgID.isEmpty,
                   let img = controller.images.first(where: { $0.id == perDiskImgID }) {
                    return img
                }
                if useManualImageOverride {
                    return globalResolvedImage
                }
                return nil
            }()
            return TDMTargetAssignment(
                disk: disk,
                model: model,
                overrideImage: explicitOverride,
                serialOverride: singleSerial ?? disk.detectedSerialHint,
                forceEraseLocked: forceCompleteSecurityErase || disk.isFileVaultLocked
            )
        }
    }

    private var confirmationAlertMessage: String {
        let prefix = controller.dryRunMode ? "[DRY-RUN SIMULATION] " : ""
        let targetLines = selectedDisks.map { disk -> String in
            let modelLabel = assignedModel(for: disk)?.modelIdentifier ?? "Manual"
            let imgLabel = resolvedImage(for: disk)?.fileName ?? "Unknown DMG"
            return "• \(disk.deviceNode) (\(disk.mediaName) — \(disk.formattedSize)) → \(modelLabel) [\(imgLabel)]"
        }.joined(separator: "\n")

        var notices: [String] = []
        if selectedDisks.count > 1 && !controller.dryRunMode {
            notices.append("SINGLE ADMIN PROMPT: All \(selectedDisks.count) parallel restores will authorize together with one macOS Administrator password prompt.")
        }
        if hasLockedDiskSelected || forceCompleteSecurityErase {
            notices.append("SECURITY COMPLETE ERASE: No password or FileVault Recovery Key is required. Locked APFS containers and partition tables will be wiped cleanly before restoring macOS.")
        }
        if verifyChecksumAfterRestore {
            notices.append("CHECKSUM VERIFICATION ENABLED: Apple ASR will verify the full image checksum after block copy (slower, strict QA).")
        }
        if selectedDisks.contains(where: \.hasSMARTWarning) {
            notices.append("WARNING: At least one selected SSD reports a SMART failure.")
        }
        if selectedDisks.contains(where: \.hasMDMProfile) {
            notices.append("NOTICE: MDM/DEP enrollment markers were detected on a selected disk.")
        }

        let extra = notices.isEmpty ? "" : "\n\n" + notices.joined(separator: "\n\n")
        return "\(prefix)This will ERASE and restore:\n\(targetLines)\(extra)"
    }

    private var repairBootConfirmationMessage: String {
        let prefix = controller.dryRunMode ? "[DRY-RUN SIMULATION] " : ""
        let targetLines = selectedDisks.map { disk in
            "• \(disk.deviceNode) (\(disk.mediaName) — \(disk.formattedSize))"
        }.joined(separator: "\n")
        return """
        \(prefix)Non-destructively extracts Apple's signed apfs.efi from the restored macOS volume, blesses Preboot with --noapfsdriver, embeds the APFS EFI Jumpstart record into the container superblock, and verifies with fsck_apfs — fixing flashing '?' folder & empty Option (⌥) boot menu on 2013–2017 Intel Macs in ~5 seconds without re-copying macOS:

        \(targetLines)
        """
    }

    private var sysprepConfirmationMessage: String {
        let prefix = controller.dryRunMode ? "[DRY-RUN SIMULATION] " : ""
        let targetLines = selectedDisks.map { disk in
            "• \(disk.deviceNode) (\(disk.mediaName) — \(disk.formattedSize))"
        }.joined(separator: "\n")
        return """
        \(prefix)This will keep macOS installed, delete all existing user accounts and user home data, clear auto-login, and reset Setup Assistant so the Mac boots directly to the clean 'Hello' screen to create a fresh user account:

        \(targetLines)
        """
    }

    private var instructionsBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "bolt.horizontal.circle.fill")
                .font(.title2)
                .foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 2) {
                Text("Intel Mac Target Disk Mode & External Hard Drive / SSD Restore")
                    .font(.headline)
                Text("Connect 1–4 Intel Macs in Target Disk Mode (Thunderbolt) OR External USB/Thunderbolt Hard Drives & SSDs. Assign any Golden Master .dmg per disk for a 3–5 minute 'Hello'-screen restore (works from both Apple Silicon & Intel Host Macs).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    badge("Host MacBook Protected & Hidden", color: .green)
                    badge(
                        controller.isZeroPromptAccessActive ? "Zero-Prompt Access: ON" : "Tip: Enable Zero-Prompt in Permissions",
                        color: controller.isZeroPromptAccessActive ? .green : .orange
                    )
                }
                .padding(.top, 2)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.blue.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var internetRecoveryRescueBanner: some View {
        let rescueActive = controller.internetRecoveryRescue.isActive
        return HStack(spacing: 14) {
            Image(systemName: "wand.and.stars.inverse")
                .font(.title2.bold())
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(
                    LinearGradient(
                        colors: [Color.orange, Color.pink],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(rescueActive
                     ? "Internet Recovery Rescue Active — \(controller.internetRecoveryRescue.stage.title)"
                     : "Internet Recovery Stuck Devices (Automated DFU → TDM)")
                    .font(.subheadline.bold())
                Text("Mac stuck on Internet Recovery globe / -2003F / -1008F? Click to auto-DFU restore BridgeOS, pull exact model from DFU ECID, watch Target Disk Mode, and confirm model, macOS DMG & restore options in one popup.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                controller.internetRecoveryRescue.openWizard(origin: .tdmRestore, app: controller)
            } label: {
                Label(
                    rescueActive ? "Open Active Rescue" : "Internet Recovery Stuck Devices",
                    systemImage: rescueActive ? "arrow.up.forward.app.fill" : "wand.and.stars"
                )
            }
            .buttonStyle(.borderedProminent)
            .tint(.pink)
            .controlSize(.regular)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.pink.opacity(0.08))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.pink.opacity(0.24), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    #if arch(arm64)
    private var appleSiliconHostBanner: some View {
        let fdaGranted = controller.managedPermissions.first(where: { $0.id == .fullDiskAccess })?.state == .granted
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "cpu.fill")
                    .font(.title3)
                    .foregroundStyle(fdaGranted ? .green : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Apple Silicon Host (M-Series) — Cross-Arch Intel Mode Active")
                        .font(.subheadline.weight(.semibold))
                    Text("APFS-only restore with --no-personalization enabled and arm64 Host Preboot Cryptexes copy blocked to protect Intel (x86_64) targets.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                badge(fdaGranted ? "Full Disk Access: ON" : "Full Disk Access: Needed", color: fdaGranted ? .green : .orange)
            }

            HStack(spacing: 10) {
                Image(systemName: fdaGranted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(fdaGranted ? .green : .orange)
                Text(
                    fdaGranted
                        ? "Direct DMG streaming ready. Keep Thunderbolt accessories allowed and your Mac unlocked during restore. Native fallback: boot Intel Mac into Recovery (Cmd+R) and run \(controller.activeDrivePath)/macdeploy."
                        : "Enable Full Disk Access for direct DMG streaming (if enabled from an older build, remove '-' and re-add '+' Yes Restore & Backup in System Settings). Native fallback: boot Intel Mac into Recovery (Cmd+R) and run \(controller.activeDrivePath)/macdeploy."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                Spacer()
                if !fdaGranted {
                    Button("Open Full Disk Access") {
                        controller.openFullDiskAccessSettings()
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((fdaGranted ? Color.green : Color.orange).opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
    #endif

    // MARK: - Collapsible Target Disk Mode Quick Guide

    private var tdmQuickGuideSection: some View {
        GroupBox {
            DisclosureGroup(isExpanded: $isTDMGuideExpanded) {
                VStack(alignment: .leading, spacing: 10) {
                    Divider()

                    guideRow(
                        icon: "power",
                        tint: .blue,
                        title: "Standard or Flashing '?' Folder Intel Mac",
                        detail: "Shut the target Intel Mac completely off (hold Power 6–10 seconds). Connect a Thunderbolt cable to this Host Mac, then press Power and immediately hold the 'T' key until the Thunderbolt/USB symbol appears on screen. Works even on a wiped SSD or flashing '?' folder."
                    )

                    guideRow(
                        icon: "cable.connector.horizontal",
                        tint: .purple,
                        title: "Use a Thunderbolt 3 / 4 / 5 Cable (Not a Charging Cable)",
                        detail: "Standard USB-C power/charging cables do NOT carry Target Disk Mode. Use a Thunderbolt 3/4/5 data cable (or Apple Thunderbolt 3-to-2 adapter for 2013–2015 Intel Macs)."
                    )

                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "checkmark.shield.fill")
                            .foregroundStyle(.green)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Host Mac: 'Allow accessories to connect'")
                                .font(.subheadline.weight(.semibold))
                            Text("If macOS asks whether to allow the Thunderbolt accessory, click Allow. For high-volume imaging stations, set 'Allow accessories to connect' to Always in Privacy & Security.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Open Privacy & Security") {
                            controller.openPrivacyAndSecuritySettings()
                        }
                        .controlSize(.small)
                    }

                    guideRow(
                        icon: "lock.open.trianglebadge.exclamationmark.fill",
                        tint: .orange,
                        title: "Locked FileVault SSDs & Firmware Tips",
                        detail: "If macOS prompts for a disk password on a FileVault-locked SSD, click Cancel — no password or Recovery Key is needed. Select the disk below and run Complete Security Erase & Restore. If a padlock asks for a Firmware Password, unlock it first (or plug in a wired USB keyboard if the built-in 'T' key is broken). Fallback: boot Recovery (Cmd + R) and run \(controller.activeDrivePath)/macdeploy."
                    )
                }
                .padding(.top, 6)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "book.closed.fill")
                        .foregroundStyle(.blue)
                    Text("How to Put an Intel Mac into Target Disk Mode (Quick Guide)")
                        .font(.headline)
                    Spacer()
                    if controller.tdmCandidateDisks.isEmpty {
                        badge("Waiting for Target Disk", color: .orange)
                    } else {
                        badge("\(controller.tdmCandidateDisks.count) Target(s) Ready", color: .green)
                    }
                }
            }
            .padding(4)
        }
    }

    private func guideRow(icon: String, tint: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - 1. Target Disk Selection (Mixed-Model Multi-Mac Parallel Queue)

    private var diskSelectionSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Text("1. Select Target Disk(s) — Auto-Detect TDM Model & Latest OS")
                        .font(.headline)
                    Spacer()
                    Toggle("Auto-Select Thunderbolt TDM", isOn: $autoSelectNewTDMDisks)
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                        .help("Automatically selects newly connected Intel Macs in Thunderbolt Target Disk Mode, detects their model, and picks the latest compatible macOS .dmg on your drive.")
                    if eligibleIdleDisks.count > 1 {
                        Button("Select All (\(eligibleIdleDisks.count))") {
                            for disk in eligibleIdleDisks {
                                selectDisk(disk)
                            }
                        }
                        .controlSize(.small)
                    }
                    if !selectedDiskIDs.isEmpty {
                        Button("Clear") {
                            selectedDiskIDs.removeAll()
                        }
                        .controlSize(.small)
                    }
                }
                .padding(.bottom, 2)

                if controller.externalConnectedDisks.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.shield.fill")
                            .foregroundStyle(.green)
                        Text("No external target disks detected (Host MacBook internal SSD is permanently protected & hidden). Connect an Intel Mac in Target Disk Mode and click Rescan Disks.")
                            .foregroundStyle(.secondary)
                    }
                    .padding(8)
                } else {
                    ForEach(controller.externalConnectedDisks) { disk in
                        let isBusy = controller.runningTargetDiskIDs.contains(disk.id)
                        let isSelected = selectedDiskIDs.contains(disk.id)
                        let canSelect = disk.isTDMTargetAllowed && !isBusy
                        let diskImage = isSelected ? resolvedImage(for: disk) : nil
                        let tooSmall = isSelected && isCapacityTooSmall(disk: disk, image: diskImage)

                        VStack(alignment: .leading, spacing: 6) {
                            Button {
                                guard canSelect else { return }
                                toggleDiskSelection(disk)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: isBusy
                                          ? "arrow.triangle.2.circlepath.circle.fill"
                                          : (disk.isTDMTargetAllowed
                                             ? (isSelected ? "checkmark.square.fill" : "square")
                                             : "lock.fill"))
                                        .foregroundStyle(isBusy ? .orange : (disk.isTDMTargetAllowed ? .blue : .secondary))

                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text("\(disk.deviceNode) — \(disk.mediaName)")
                                                .font(.subheadline.weight(.semibold))
                                            if disk.isThunderbolt {
                                                badge("THUNDERBOLT", color: .blue)
                                            }
                                            if isBusy {
                                                badge("RESTORING", color: .orange)
                                            }
                                            if disk.isFileVaultLocked {
                                                badge("LOCKED / NO PASSWORD", color: .red)
                                            } else if disk.encryptedVolumeCount > 0 && disk.isTDMTargetAllowed {
                                                badge("FILEVAULT", color: .orange)
                                            }
                                            if tooSmall {
                                                badge("CAPACITY TOO SMALL", color: .red)
                                            }
                                            if disk.hasSMARTWarning {
                                                badge("SMART FAILING", color: .red)
                                            }
                                            if disk.hasMDMProfile {
                                                badge("MDM / DEP", color: .orange)
                                            }
                                            diskDetectionBadge(for: disk)
                                            if let sn = disk.detectedSerialHint {
                                                badge("SN: \(sn)", color: .teal)
                                            }
                                        }
                                        HStack(spacing: 8) {
                                            Text("\(disk.formattedSize) • Bus: \(disk.busProtocol) • SMART: \(disk.smartStatus)")
                                            if let osDesc = disk.detectedOSDescription {
                                                Text("• Installed: \(osDesc)")
                                            } else if disk.isFileVaultLocked {
                                                Text("• Encrypted APFS locked (complete erase available)")
                                                    .foregroundStyle(.red)
                                            }
                                        }
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if isBusy {
                                        Text("Active Job")
                                            .font(.caption2.bold())
                                            .foregroundStyle(.orange)
                                    } else if let block = disk.safetyBlockReason {
                                        Text(block)
                                            .font(.caption2)
                                            .foregroundStyle(.orange)
                                    } else {
                                        Text(isSelected ? "Queued" : "Eligible Target")
                                            .font(.caption2.bold())
                                            .foregroundStyle(isSelected ? .blue : .green)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(!canSelect)

                            // Inline Per-Disk Model & Image Assignment (enables Mixed-Model Parallel Restore)
                            if isSelected && !isBusy {
                                Divider()
                                HStack(spacing: 10) {
                                    Text("Model:")
                                        .font(.caption.bold())
                                        .foregroundStyle(.secondary)
                                    Picker("Disk Model", selection: Binding(
                                        get: { perDiskModelIDs[disk.id] ?? selectedModelID },
                                        set: {
                                            perDiskModelIDs[disk.id] = $0
                                            manuallyEditedModelDiskIDs.insert(disk.id)
                                            controller.rememberConfirmedTDMModel($0, for: disk)
                                        }
                                    )) {
                                        ForEach(controller.intelModels) { model in
                                            Text("\(model.modelIdentifier) — \(model.marketingName) (\(model.latestOSLabel))")
                                                .tag(model.modelIdentifier)
                                        }
                                    }
                                    .labelsHidden()
                                    .controlSize(.small)
                                    .frame(maxWidth: 320)

                                    Text("Image:")
                                        .font(.caption.bold())
                                        .foregroundStyle(.secondary)
                                    Picker("Disk Image", selection: Binding(
                                        get: { perDiskOverrideImageIDs[disk.id] ?? "" },
                                        set: { perDiskOverrideImageIDs[disk.id] = $0 }
                                    )) {
                                        Text("Auto (Latest Compatible OS)").tag("")
                                        ForEach(controller.images) { img in
                                            Text("\(img.fileName) (\(img.formattedSize))").tag(img.id)
                                        }
                                    }
                                    .labelsHidden()
                                    .controlSize(.small)
                                    .frame(maxWidth: 230)

                                    Spacer()

                                    diskResolvedImageBadge(for: disk, tooSmall: tooSmall)
                                }
                                .padding(.leading, 26)

                                diskBlankDiagnosticAndGuardRows(for: disk)
                            }
                        }
                        .padding(8)
                        .background(isSelected ? Color.accentColor.opacity(0.10) : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            .padding(4)
        }
    }

    @ViewBuilder
    private func diskDetectionBadge(for disk: ConnectedDiskInfo) -> some View {
        if let hint = disk.detectedModelHint {
            let aTag = IntelTDMModelDetector.aNumber(forModelIdentifier: hint).map { " (\($0))" } ?? ""
            let srcSuffix = disk.detectedModelSource.map { " • \($0)" } ?? ""
            badge("Verified: \(hint)\(aTag)\(srcSuffix)", color: .green)
        } else if manuallyEditedModelDiskIDs.contains(disk.id),
                  let chosen = perDiskModelIDs[disk.id] {
            let aTag = IntelTDMModelDetector.aNumber(forModelIdentifier: chosen).map { " (\($0))" } ?? ""
            badge("Confirmed: \(chosen)\(aTag)", color: .green)
        } else if let res = disk.hardwareCandidateResolution, res.tier == .hardwareUniformOS {
            let osLabel = res.safeCommonMaxOSName.map { " → \($0) \(res.safeCommonMaxOSMajor ?? 0)" } ?? ""
            badge("Hardware OS Match: \(res.generationSummary ?? "Intel Mac")\(osLabel)", color: .blue)
        } else if let res = disk.hardwareCandidateResolution, res.tier == .hardwareAmbiguousOS {
            let branches = res.quickConfirmBranches.map { "\($0.maxOSName) \($0.maxOSMajor)" }
            let uniqueOS = Array(NSOrderedSet(array: branches)) as? [String] ?? branches
            badge("Blank SSD • Confirm Model (\(uniqueOS.joined(separator: " vs ")))", color: .orange)
        } else if disk.isTDMTargetAllowed {
            badge("Blank / External SSD — Select Model, A-Number, or Scan Serial", color: .orange)
        }
    }

    @ViewBuilder
    private func diskResolvedImageBadge(for disk: ConnectedDiskInfo, tooSmall: Bool) -> some View {
        let compat = incompatibilityStatus(for: disk)
        if case let .incompatibleOS(imgMajor, _, _, maxMajor, maxName) = compat {
            badge("⊘ INCOMPATIBLE: macOS \(imgMajor) > Max \(maxName) \(maxMajor)", color: .red)
        } else if case let .tooOldOS(imgVersion, _, _, minOSLabel) = compat {
            badge("⊘ TOO OLD: macOS \(imgVersion) < Min \(minOSLabel)", color: .red)
        } else if needsAmbiguousOSConfirmation(for: disk) {
            badge("Confirm Model First (Avoids ⊘)", color: .orange)
        } else if let match = resolvedImageMatch(for: disk) {
            let img = match.image
            if tooSmall {
                badge("Image \(img.formattedSize) > Disk \(disk.formattedSize)", color: .red)
            } else if match.quality == .latestAvailableFallback, let model = assignedModel(for: disk) {
                badge("✓ Latest on Drive: \(img.displayOS) (Max: \(model.latestOSName))", color: .blue)
            } else {
                badge("✓ Latest OS: \(img.fileName) (\(img.formattedSize))", color: .green)
            }
        } else if let model = assignedModel(for: disk) {
            badge("Missing Compatible Image (Max: \(model.latestOSName) \(model.latestOSMajor))", color: .orange)
        } else {
            badge("Missing Compatible OS Image", color: .orange)
        }
    }

    @ViewBuilder
    private func diskBlankDiagnosticAndGuardRows(for disk: ConnectedDiskInfo) -> some View {
        let compat = incompatibilityStatus(for: disk)
        if let warnMsg = compat.warningMessage {
            HStack(spacing: 8) {
                Image(systemName: "nosign")
                    .foregroundStyle(.red)
                Text(warnMsg)
                    .font(.caption)
                    .foregroundStyle(.red)
                Spacer()
                Button("Use Auto Compatible OS") {
                    perDiskOverrideImageIDs[disk.id] = ""
                    useManualImageOverride = false
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                .tint(.red)
            }
            .padding(8)
            .background(Color.red.opacity(0.09))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .padding(.leading, 26)
        }

        if needsAmbiguousOSConfirmation(for: disk),
           let res = disk.hardwareCandidateResolution,
           !res.quickConfirmBranches.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.shield.fill")
                        .foregroundStyle(.orange)
                    Text("\(res.generationSummary ?? "Blank Intel Mac") spans multiple max macOS versions — tap your model to avoid a ⊘ boot error (or scan Serial barcode):")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                }
                HStack(spacing: 8) {
                    ForEach(res.quickConfirmBranches) { branch in
                        Button(branch.label) {
                            perDiskModelIDs[disk.id] = branch.representativeModelID
                            manuallyEditedModelDiskIDs.insert(disk.id)
                            if selectedDisks.count == 1 {
                                selectedModelID = branch.representativeModelID
                            }
                            controller.rememberConfirmedTDMModel(branch.representativeModelID, for: disk)
                        }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                        .tint(.blue)
                    }
                    Spacer()
                    if disk.hardwareFingerprint != nil {
                        Button {
                            controller.copyTDMHardwareFingerprint(for: disk)
                        } label: {
                            Label("Copy Fingerprint", systemImage: "doc.on.clipboard")
                        }
                        .controlSize(.small)
                    }
                }
            }
            .padding(8)
            .background(Color.orange.opacity(0.09))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .padding(.leading, 26)
        } else if disk.detectedModelHint == nil, disk.hardwareFingerprint != nil {
            HStack(spacing: 8) {
                if let ssd = disk.hardwareFingerprint?.ssdModel {
                    Text("Detected SSD Hardware: \(ssd)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    controller.copyTDMHardwareFingerprint(for: disk)
                } label: {
                    Label("Copy TDM Hardware Fingerprint", systemImage: "doc.on.clipboard")
                }
                .controlSize(.mini)
                .buttonStyle(.bordered)
            }
            .padding(.leading, 26)
        }
    }

    private func selectDisk(_ disk: ConnectedDiskInfo) {
        selectedDiskIDs.insert(disk.id)
        if perDiskModelIDs[disk.id] == nil {
            if let hint = disk.detectedModelHint,
               controller.intelModels.contains(where: { $0.modelIdentifier == hint }) {
                perDiskModelIDs[disk.id] = hint
                if selectedDiskIDs.count == 1 {
                    selectedModelID = hint
                }
            } else if let firstCandidate = disk.narrowedCandidateModelIDs.first,
                      controller.intelModels.contains(where: { $0.modelIdentifier == firstCandidate }) {
                perDiskModelIDs[disk.id] = firstCandidate
                if selectedDiskIDs.count == 1 {
                    selectedModelID = firstCandidate
                }
            } else {
                perDiskModelIDs[disk.id] = selectedModelID
            }
        }
        if selectedDiskIDs.count == 1, let sn = disk.detectedSerialHint, !sn.isEmpty {
            serialInput = sn
        }
    }

    private func toggleDiskSelection(_ disk: ConnectedDiskInfo) {
        if selectedDiskIDs.contains(disk.id) {
            selectedDiskIDs.remove(disk.id)
            knownAutoHandledDiskIDs.insert(disk.id)
        } else {
            selectDisk(disk)
        }
    }

    private func applyAutomaticTDMDetection(for disks: [ConnectedDiskInfo]) {
        let eligible = disks.filter { $0.isTDMTargetAllowed && !controller.runningTargetDiskIDs.contains($0.id) }
        for disk in eligible {
            // Auto-assign detected Intel model unless technician manually edited this disk's model
            if !manuallyEditedModelDiskIDs.contains(disk.id) {
                if let hint = disk.detectedModelHint,
                   controller.intelModels.contains(where: { $0.modelIdentifier == hint }) {
                    perDiskModelIDs[disk.id] = hint
                } else if disk.detectionConfidenceTier == .hardwareUniformOS,
                          let firstCandidate = disk.narrowedCandidateModelIDs.first,
                          controller.intelModels.contains(where: { $0.modelIdentifier == firstCandidate }) {
                    perDiskModelIDs[disk.id] = firstCandidate
                }
            }

            // Auto-select newly plugged Thunderbolt TDM Macs when Auto-Select is enabled
            if autoSelectNewTDMDisks && disk.isThunderbolt && !knownAutoHandledDiskIDs.contains(disk.id) {
                knownAutoHandledDiskIDs.insert(disk.id)
                selectDisk(disk)
                isTDMGuideExpanded = false
            }
        }

        // Keep default model picker & serial synced when a single auto-detected TDM disk is selected
        if selectedDisks.count == 1, let only = selectedDisks.first {
            if let assigned = perDiskModelIDs[only.id],
               controller.intelModels.contains(where: { $0.modelIdentifier == assigned }) {
                selectedModelID = assigned
            }
            if serialInput.isEmpty, let sn = only.detectedSerialHint, !sn.isEmpty {
                serialInput = sn
            }
        }
    }

    // MARK: - 2. Default Model & Image Selection

    private var modelAndImageSection: some View {
        GroupBox("2. Default Intel Mac Model & Automatic Latest OS Image") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    TextField("Enter bottom-case A-Number (e.g. A2179, A2141) or Model (MacBookAir9,1)…", text: $modelSearchText)
                        .textFieldStyle(.roundedBorder)
                    Picker("Model", selection: $selectedModelID) {
                        ForEach(filteredModels) { model in
                            Text("\(model.modelIdentifier) — \(model.marketingName) (\(model.latestOSLabel))")
                                .tag(model.modelIdentifier)
                        }
                    }
                    .labelsHidden()

                    Button {
                        Task {
                            if let hit = await controller.probeBlankT2ModelViaUSB() {
                                selectedModelID = hit.modelID
                                for disk in selectedDisks {
                                    perDiskModelIDs[disk.id] = hit.modelID
                                    manuallyEditedModelDiskIDs.insert(disk.id)
                                    controller.rememberConfirmedTDMModel(hit.modelID, for: disk)
                                }
                            }
                        }
                    } label: {
                        Label(
                            controller.isProbingBlankT2Model ? "Probing T2..." : "Identify Blank T2 (DFU Probe)",
                            systemImage: "wave.3.right.circle.fill"
                        )
                    }
                    .controlSize(.small)
                    .disabled(controller.isProbingBlankT2Model)
                    .help("Read-only USB CPID:8012 / BDID hardware probe to identify a wiped Intel T2 Mac automatically.")

                    if !selectedDisks.isEmpty {
                        Button("Apply to All Selected") {
                            for disk in selectedDisks {
                                perDiskModelIDs[disk.id] = selectedModelID
                                manuallyEditedModelDiskIDs.insert(disk.id)
                                controller.rememberConfirmedTDMModel(selectedModelID, for: disk)
                            }
                        }
                        .controlSize(.small)
                    }
                }

                if let model = selectedModel {
                    HStack(spacing: 16) {
                        Label("Latest Official OS: \(model.latestOSLabel)", systemImage: "sparkles")
                            .font(.subheadline.weight(.medium))
                        if let aNum = IntelTDMModelDetector.aNumber(forModelIdentifier: model.modelIdentifier) {
                            badge(aNum, color: .indigo)
                        }
                        Label(model.hasT2 ? "Apple T2 Security Chip" : "Non-T2 Intel Mac", systemImage: model.hasT2 ? "lock.shield.fill" : "cpu")
                            .font(.subheadline)
                            .foregroundStyle(model.hasT2 ? .orange : .secondary)
                    }
                }

                Divider()

                Toggle("Manually override restore .dmg image for all disks (unless overridden per disk)", isOn: $useManualImageOverride)

                if useManualImageOverride {
                    Picker("Select .dmg Image", selection: $manualImageID) {
                        Text("Choose an image…").tag(String?.none)
                        ForEach(controller.images) { img in
                            Text("\(img.fileName) (\(img.displayOS) • \(img.formattedSize))")
                                .tag(Optional(img.id))
                        }
                    }
                }

                if let img = globalResolvedImage {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Default Resolved Image: \(img.fileName)")
                                .font(.subheadline.bold())
                            Text("\(img.displayOS) • \(img.formattedSize) • \(img.manifest != nil ? "Verified Manifest" : "Legacy Image")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.green.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("No compatible .dmg found in \(controller.activeDrivePath)/imgs for this Intel model. Download or capture one in Backup & Images.")
                            .font(.caption)
                        Spacer()
                        Button("Open Master Downloader") {
                            controller.selectedBackupTab = .masterDownloader
                            controller.selectedSection = .backupAndImages
                        }
                        .controlSize(.small)
                    }
                    .padding(8)
                    .background(Color.orange.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
            .padding(6)
        }
    }

    // MARK: - 3. Safety, Verification, Handoff & QC Metadata

    private var restoreOptionsAndQCSection: some View {
        GroupBox("3. Restore Safety, Verification & QC Audit Metadata") {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(isOn: $forceCompleteSecurityErase) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Complete Security Erase (No Password / No Recovery Key)")
                            .font(.subheadline.weight(.medium))
                        Text("Destroys FileVault-locked APFS containers and wipes partition tables before restoring. Always enabled automatically for locked disks.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle(isOn: $verifyChecksumAfterRestore) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Verify Checksum After Restore (Strict QA)")
                            .font(.subheadline.weight(.medium))
                        Text("Runs full ASR block verification on checksummed images (UDZO/ULFO). Legacy raw UDRW images without a UDIF checksum automatically switch to --noverify.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                #if !arch(arm64)
                if let fda = controller.managedPermissions.first(where: { $0.id == .fullDiskAccess }),
                   fda.state != .granted {
                    HStack(spacing: 8) {
                        Image(systemName: "lock.shield")
                            .foregroundStyle(.orange)
                        Text("Tip: Grant Full Disk Access in System Settings so root restores can stream DMGs and write audit CSVs directly on \(controller.activeDrivePath).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Open Full Disk Access") {
                            controller.openFullDiskAccessSettings()
                        }
                        .controlSize(.small)
                    }
                    .padding(8)
                    .background(Color.orange.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                #endif

                HStack(spacing: 24) {
                    Toggle("Auto-Eject Target Disk When Finished", isOn: $autoEjectWhenFinished)
                    Toggle("Ensure Restored Volume Named \"Macintosh HD\"", isOn: $renameToMacintoshHD)
                }
                .font(.subheadline)

                Divider()

                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(selectedDisks.count > 1 ? "Serial Number (Auto per disk in batch mode)" : "Scanned Serial Number")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        TextField("Scan barcode or type 12-char Serial (auto-detects Intel model)…", text: $serialInput)
                            .textFieldStyle(.roundedBorder)
                            .disabled(selectedDisks.count > 1)
                        if let banner = serialDecodeBanner {
                            Text(banner)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.green)
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Technician QC Notes")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        TextField("e.g. Battery replaced, screen clean, Grade A", text: $notesInput)
                            .textFieldStyle(.roundedBorder)
                    }
                }
            }
            .padding(6)
        }
    }

    // MARK: - Action Row

    private var actionRow: some View {
        HStack {
            if hasAnyIncompatibleOSWarning {
                Label("Zero-⊘ Guard: Selected DMG exceeds the Mac's maximum supported macOS. Switch to a compatible image before restoring.", systemImage: "nosign")
                    .font(.caption)
                    .foregroundStyle(.red)
            } else if hasAnyAmbiguousUnconfirmedDisk {
                Label("Confirm blank Mac model above (e.g. Air vs Pro) or scan Serial barcode so the exact compatible macOS is selected.", systemImage: "exclamationmark.shield.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if hasCapacityWarning {
                Label("Capacity Guard: One or more selected disks are smaller than the assigned DMG image.", systemImage: "xmark.octagon.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            } else if hasLockedDiskSelected {
                Label("Locked FileVault SSD detected — Complete Security Erase will run automatically.", systemImage: "lock.trianglebadge.exclamationmark.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            } else if hasAnyT2Selected {
                Label("T2 Mac (TDM): If target boots to Internet Recovery, hold Cmd+R → Startup Security Utility → Medium/No Security (or restore in Recovery for Full Security).", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Spacer()
            Button {
                showingRepairBootConfirmation = true
            } label: {
                let count = selectedDisks.count
                let repairLabel = controller.dryRunMode
                    ? (count > 1 ? "Simulate Boot Repair (\(count))" : "Simulate Boot Repair")
                    : (count > 1 ? "Repair Intel Boot (\(count))" : "Repair Intel Boot (apfs.efi + Bless)")
                Label(repairLabel, systemImage: "wrench.and.screwdriver.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(.teal)
            .disabled(selectedDisks.isEmpty)
            .help("Fixes flashing '?' folder & missing Option (⌥) Boot Picker drive on already-restored 2013–2017 Intel Macs in ~5 seconds without erasing macOS.")

            Button {
                showingSysprepConfirmation = true
            } label: {
                let count = selectedDisks.count
                let sysprepLabel = controller.dryRunMode
                    ? (count > 1 ? "Simulate Sysprep (\(count))" : "Simulate Sysprep (Dry-Run)")
                    : (count > 1 ? "Clean User Data & Sysprep (\(count))" : "Clean User Data & Sysprep (Hello Screen)")
                Label(sysprepLabel, systemImage: "sparkles")
            }
            .buttonStyle(.borderedProminent)
            .tint(.purple)
            .disabled(selectedDisks.isEmpty || hasLockedDiskSelected)
            .help(hasLockedDiskSelected
                  ? "Sysprep requires an unlocked macOS volume. For FileVault-locked SSDs, use Complete Security Erase & Restore."
                  : "Deletes all existing user accounts & user home data on the selected restored Mac(s) and resets Setup Assistant to the fresh 'Hello' screen without erasing macOS.")

            Button {
                showingEraseConfirmation = true
            } label: {
                let count = selectedDisks.count
                let labelText: String = {
                    if controller.dryRunMode {
                        return count > 1 ? "Simulate Parallel TDM Restore (\(count))" : "Simulate TDM Restore (Dry-Run)"
                    }
                    if hasLockedDiskSelected || forceCompleteSecurityErase {
                        return count > 1 ? "Complete Security Erase & Restore (\(count) Parallel)" : "Complete Security Erase & Restore"
                    }
                    return count > 1 ? "Erase & Restore Selected (\(count) Parallel)" : "Erase & Restore Target Mac"
                }()
                Label(labelText, systemImage: "bolt.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(controller.dryRunMode ? .orange : .red)
            .disabled(!allSelectedDisksReady)
        }
    }

    // MARK: - Prominent Top-of-Screen Live Restore Activity Tracker (Unified Progress Hero)

    private func liveRestoreActivityHero(scrollProxy: ScrollViewProxy) -> some View {
        let runningJobs = activeOrRecentTDMJobs.filter(\.isRunning)
        let displayedJobs = runningJobs.isEmpty ? Array(activeOrRecentTDMJobs.prefix(2)) : runningJobs
        let items: [OperationHeroItem] = displayedJobs.map { job in
            let stepLine = job.isRunning
                ? (job.currentStep.isEmpty ? "Working..." : job.currentStep)
                : (job.lastResultMessage ?? "Completed")
            let stages = OperationStageMapper.tdmStages(forTitle: job.title)
            let stageIdx = OperationStageMapper.tdmStageIndex(
                title: job.title,
                step: job.currentStep,
                progress: job.progress,
                isRunning: job.isRunning,
                didFail: job.didFail
            )
            return OperationHeroItem(
                id: job.id.uuidString,
                title: job.title,
                subtitle: stepLine,
                progress: job.progress,
                isRunning: job.isRunning,
                isDryRun: job.isDryRun,
                didFail: job.didFail,
                startedAt: job.startedAt,
                completedAt: job.completedAt,
                accentColor: .blue,
                stages: stages,
                activeStageIndex: stageIdx,
                isCancelling: controller.cancellingJobIDs.contains(job.id),
                onCancel: job.isRunning ? {
                    if job.isDryRun {
                        Task { await controller.cancelJob(id: job.id) }
                    } else {
                        pendingCancelTDMJob = job
                    }
                } : nil,
                onSelect: { controller.selectJob(job.id) }
            )
        }

        return LiveOperationProgressHeroSection(
            runningTitle: "Live Restore Progress — Real-Time Status",
            completedTitle: "Latest Restore Result",
            accentColor: .blue,
            items: items,
            onViewConsole: {
                withAnimation(.easeInOut(duration: 0.25)) {
                    scrollProxy.scrollTo("tdmLiveConsoleBottom", anchor: .bottom)
                }
            }
        )
    }

    // MARK: - Active & Recent Parallel TDM Queue

    private var parallelQueueSection: some View {
        GroupBox("Active & Recent TDM Restore Queue (\(activeOrRecentTDMJobs.count))") {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(spacing: 8) {
                    ForEach(activeOrRecentTDMJobs) { job in
                        let jobState = job.asActiveJobState()
                        let isSelected = controller.selectedJobID == job.id
                        HStack(spacing: 10) {
                            Image(systemName: job.isRunning
                                  ? "gearshape.2.fill"
                                  : (job.didFail ? "xmark.circle.fill" : "checkmark.circle.fill"))
                                .foregroundStyle(job.isRunning ? .blue : (job.didFail ? .red : .green))

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(job.title)
                                        .font(.subheadline.bold())
                                    if job.isDryRun {
                                        badge("DRY-RUN", color: .orange)
                                    }
                                    Spacer()
                                    Text(jobState.formattedElapsed(now: context.date))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    if let eta = jobState.formattedETA(now: context.date) {
                                        Text("• \(eta)")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.blue)
                                    }
                                    Text("\(Int(job.progress * 100))%")
                                        .font(.caption.bold().monospacedDigit())
                                }
                                ProgressView(value: job.progress)
                                    .progressViewStyle(.linear)
                                    .tint(job.didFail ? .red : .accentColor)
                                Text(job.isRunning ? job.currentStep : (job.lastResultMessage ?? "Finished"))
                                    .font(.caption)
                                    .foregroundStyle(job.didFail ? .red : .secondary)
                                    .lineLimit(1)
                            }

                            if job.isRunning {
                                let isCancelling = controller.cancellingJobIDs.contains(job.id)
                                Button(isCancelling ? "Cancelling…" : "Cancel", role: .destructive) {
                                    if job.isDryRun {
                                        Task { await controller.cancelJob(id: job.id) }
                                    } else {
                                        pendingCancelTDMJob = job
                                    }
                                }
                                .controlSize(.small)
                                .disabled(isCancelling)
                            }
                        }
                        .padding(8)
                        .background(isSelected ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.06))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            controller.selectJob(job.id)
                        }
                    }
                }
                .padding(4)
            }
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.bold())
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color.opacity(0.16))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }
}
