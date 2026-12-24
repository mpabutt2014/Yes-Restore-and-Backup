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
    @State private var showingAddUserSheet: Bool = false
    @State private var pendingCancelTDMJob: ParallelJobState?

    // Compact progressive-disclosure & live-scroll UI state
    @State private var showingTDMGuidePopover: Bool = false
    @State private var showFallbackModelSection: Bool = false
    @State private var consoleExpandTrigger: Int = 0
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
            .sheet(isPresented: $showingAddUserSheet) {
                AddTargetUserSheet(
                    targetDisks: selectedDisks,
                    isDryRun: controller.dryRunMode,
                    defaultAutoEject: autoEjectWhenFinished
                ) { config in
                    startConfirmedAddUser(config: config)
                }
            }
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
            .onChange(of: controller.lastScannedBarcodeSerial) { _, scanned in
                guard let scanned, !scanned.isEmpty, selectedDisks.count <= 1 else { return }
                if serialInput != scanned {
                    serialInput = scanned
                }
            }
            .onChange(of: controller.preferredTDMOverrideImageID) { _, newID in
                syncPreferredTDMOverride(newID)
            }
            .onChange(of: useManualImageOverride) { _, enabled in
                if !enabled {
                    controller.preferredTDMOverrideImageID = nil
                } else if let manualImageID {
                    controller.preferredTDMOverrideImageID = manualImageID
                }
            }
            .onChange(of: manualImageID) { _, newID in
                if useManualImageOverride {
                    controller.preferredTDMOverrideImageID = newID
                }
            }
    }

    private var mainScrollView: some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    compactReadinessStrips
                        .id("tdmLiveTrackerTop")
                    if !activeOrRecentTDMJobs.isEmpty {
                        liveRestoreActivityHero(scrollProxy: scrollProxy)
                    }
                    diskSelectionSection
                    restoreOptionsAndQCSection
                    modelAndImageSection
                    if controller.auth.isAdmin {
                        LiveConsoleView(
                            controller: controller,
                            collapsibleWhenIdle: true,
                            showProgressHero: activeOrRecentTDMJobs.isEmpty,
                            externalExpandTrigger: consoleExpandTrigger
                        )
                        .id("tdmLiveConsoleBottom")
                    }
                }
                .padding(18)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                StickyBottomActionBar {
                    actionRow
                }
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
                controller.internetRecoveryRescue.openWizard(origin: .tdmRestore, app: controller)
            } label: {
                Label(
                    controller.internetRecoveryRescue.isActive ? "Active Rescue…" : "Rescue Stuck Mac",
                    systemImage: "wand.and.stars.inverse"
                )
            }
            .buttonStyle(.borderedProminent)
            .tint(.pink)
            .help("Automated DFU → ECID Lock → Target Disk Mode rescue for Macs stuck on Internet Recovery globe / -2003F / -1008F.")

            Button {
                showingTDMGuidePopover.toggle()
            } label: {
                Label("TDM Guide", systemImage: "questionmark.circle")
            }
            .help("How to enter Target Disk Mode & cable/FileVault tips")
            .popover(isPresented: $showingTDMGuidePopover, arrowEdge: .bottom) {
                tdmQuickGuidePopoverContent
            }

            if controller.auth.isAdmin {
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
            }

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
        syncPreferredTDMOverride(controller.preferredTDMOverrideImageID)
        if globalResolvedImage == nil || useManualImageOverride {
            showFallbackModelSection = true
        }
        applyAutomaticTDMDetection(for: controller.externalConnectedDisks)
        applyRescuePreselection(diskID: controller.rescuePreselectedDiskID, modelID: controller.rescuePreselectedModelID)
    }

    private func syncPreferredTDMOverride(_ preferredID: String?) {
        guard let preferredID, !preferredID.isEmpty else {
            if useManualImageOverride && manualImageID != nil && controller.preferredTDMOverrideImageID == nil {
                useManualImageOverride = false
                manualImageID = nil
            }
            return
        }
        guard controller.images.contains(where: { $0.id == preferredID }) else { return }
        if manualImageID != preferredID {
            manualImageID = preferredID
        }
        if !useManualImageOverride {
            useManualImageOverride = true
        }
        showFallbackModelSection = true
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

    private func startConfirmedAddUser(config: TargetUserProvisioningConfig) {
        let targets = selectedDisks
        selectedDiskIDs.removeAll()
        perDiskModelIDs.removeAll()
        perDiskOverrideImageIDs.removeAll()
        liveTrackerScrollTrigger += 1
        Task {
            await controller.runTargetDiskAddUser(
                disks: targets,
                config: config
            )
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

    // MARK: - Compact Readiness & Active Rescue Strips (Hidden When Healthy)

    @ViewBuilder
    private var compactReadinessStrips: some View {
        let fdaGranted = controller.managedPermissions.first(where: { $0.id == .fullDiskAccess })?.state == .granted

        VStack(alignment: .leading, spacing: 8) {
            if controller.internetRecoveryRescue.isActive {
                InlineNoticeBar(
                    icon: "wand.and.stars.inverse",
                    message: "Internet Recovery Rescue Active — \(controller.internetRecoveryRescue.stage.title)",
                    tint: .pink
                ) {
                    Button("Open Active Rescue") {
                        controller.internetRecoveryRescue.openWizard(origin: .tdmRestore, app: controller)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.pink)
                    .controlSize(.small)
                }
            }

            if controller.auth.isAdmin && !fdaGranted {
                InlineNoticeBar(
                    icon: "exclamationmark.triangle.fill",
                    message: "Full Disk Access recommended for direct DMG streaming & audit logs on \(controller.activeDrivePath).",
                    tint: .orange
                ) {
                    Button("Open Full Disk Access") {
                        controller.openFullDiskAccessSettings()
                    }
                    .controlSize(.small)
                }
            }

            if controller.auth.isAdmin && !controller.isZeroPromptAccessActive {
                InlineNoticeBar(
                    icon: "key.fill",
                    message: "Zero-Prompt Access is OFF — enable once in Permissions so TDM restores never prompt for your password.",
                    tint: .orange
                ) {
                    Button("Setup Zero-Prompt") {
                        controller.selectedSection = .permissions
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private var tdmQuickGuidePopoverContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Target Disk Mode Quick Guide")
                .font(.headline)

            Divider()

            guideRow(
                icon: "power",
                tint: .blue,
                title: "Enter Target Disk Mode (Intel Mac)",
                detail: "Shut the Intel Mac completely off (hold Power 6–10s). Connect a Thunderbolt cable, press Power, and hold 'T' until the Thunderbolt/USB symbol appears."
            )

            guideRow(
                icon: "cable.connector.horizontal",
                tint: .purple,
                title: "Use Thunderbolt 3 / 4 / 5 Cable",
                detail: "Standard USB-C charging cables do NOT carry TDM. Use a Thunderbolt data cable (or Apple TB3-to-TB2 adapter for 2013–2015 Macs)."
            )

            guideRow(
                icon: "lock.open.trianglebadge.exclamationmark.fill",
                tint: .orange,
                title: "FileVault-Locked SSDs & Recovery Fallback",
                detail: "If macOS prompts for a disk password, click Cancel — no password needed; select the disk and run Complete Security Erase & Restore. Fallback: Recovery (Cmd+R) → \(controller.activeDrivePath)/macdeploy."
            )

            HStack {
                Spacer()
                Button("Open Privacy & Security") {
                    controller.openPrivacyAndSecuritySettings()
                }
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 440)
    }

    private func guideRow(icon: String, tint: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - 1. Target Disk Selection (Mixed-Model Multi-Mac Parallel Queue)

    private var diskSelectionSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Text("1. Select Target Disk(s)")
                        .font(.headline)
                    StatusPill(text: "Host Mac Protected", icon: "lock.shield.fill", tint: .green)
                    Spacer()
                    Button {
                        controller.internetRecoveryRescue.openWizard(origin: .tdmRestore, app: controller)
                    } label: {
                        Label(
                            controller.internetRecoveryRescue.isActive ? "Active Rescue…" : "Rescue Stuck Mac",
                            systemImage: "wand.and.stars.inverse"
                        )
                    }
                    .buttonStyle(BenchSecondaryButtonStyle(tint: .pink, compact: true))
                    .help("Guided Internet Recovery Rescue for Intel Macs stuck on Globe / -2003F / -1008F")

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
                        .buttonStyle(BenchSecondaryButtonStyle(tint: .blue, compact: true))
                    }
                    if !selectedDiskIDs.isEmpty {
                        Button("Clear") {
                            selectedDiskIDs.removeAll()
                        }
                        .buttonStyle(BenchSecondaryButtonStyle(tint: .secondary, compact: true))
                    }
                }
                .padding(.bottom, 2)

                HStack(spacing: 8) {
                    TextField("Quick Identify: Type A-Number (A2179) or scan 12-char Serial…", text: $modelSearchText)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                    TextField("Scan Serial (QC + Auto-Model)…", text: $serialInput)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .frame(maxWidth: 210)
                        .disabled(selectedDisks.count > 1)
                    Button {
                        controller.isBarcodeScannerPresented = true
                    } label: {
                        Label("Scan", systemImage: "barcode.viewfinder")
                    }
                    .buttonStyle(BenchSecondaryButtonStyle(tint: .blue, compact: true))
                    .help("Fast Barcode Serial Entry (⌘B) — strips Apple box 'S' prefix automatically")
                    .disabled(selectedDisks.count > 1)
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
                            controller.isProbingBlankT2Model ? "Probing…" : "Probe Blank T2",
                            systemImage: "wave.3.right.circle.fill"
                        )
                    }
                    .buttonStyle(BenchSecondaryButtonStyle(tint: .orange, compact: true))
                    .disabled(controller.isProbingBlankT2Model)
                    .help("Read-only USB CPID:8012 / BDID hardware probe to identify a wiped Intel T2 Mac automatically.")
                }

                if let banner = serialDecodeBanner {
                    Text(banner)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)
                }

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
                                                if let spd = disk.usbLinkSpeed, spd.speedMbps >= 20_000 {
                                                    badge("THUNDERBOLT \(spd.speedMbps / 1000) Gb/s", color: .blue)
                                                } else {
                                                    badge("THUNDERBOLT", color: .blue)
                                                }
                                            }
                                            if let link = disk.usbLinkSpeed {
                                                if link.isSlowUSB2 {
                                                    badge("SLOW CABLE • \(link.label)", color: .orange)
                                                } else if !disk.isThunderbolt {
                                                    badge(link.label, color: .teal)
                                                }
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
                                        if let link = disk.usbLinkSpeed, link.isSlowUSB2 {
                                            HStack(spacing: 4) {
                                                Image(systemName: "cable.connector.slash")
                                                Text("Slow \(link.label) cable detected — swap to a USB-3 / Thunderbolt data cable for up to 10× faster restores.")
                                            }
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.orange)
                                        }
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
                                            let compatTag: String = {
                                                guard let model = assignedModel(for: disk) else { return "" }
                                                return controller.compatibilityStatus(for: img, on: model).isIncompatible
                                                    ? " [⊘ Incompatible]"
                                                    : " [✓ Compatible]"
                                            }()
                                            Text("\(img.fileName) (\(img.formattedSize))\(compatTag)").tag(img.id)
                                        }
                                    }
                                    .labelsHidden()
                                    .controlSize(.small)
                                    .frame(maxWidth: 260)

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
                showingTDMGuidePopover = false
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
        GroupBox {
            DisclosureGroup(isExpanded: $showFallbackModelSection) {
                VStack(alignment: .leading, spacing: 10) {
                    Divider()
                        .padding(.vertical, 2)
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
                        Text(
                            controller.auth.isAdmin
                                ? "No compatible .dmg found in \(controller.activeDrivePath)/imgs for this Intel model. Download or capture one in Backup & Images."
                                : "No compatible .dmg found on the bench drive for this Intel model. Rescan images or check Restore Images."
                        )
                            .font(.caption)
                        Spacer()
                        if controller.auth.isAdmin {
                            Button("Open Master Downloader") {
                                controller.selectedBackupTab = .masterDownloader
                                controller.selectedSection = .backupAndImages
                            }
                            .buttonStyle(BenchSecondaryButtonStyle(tint: .orange, compact: true))
                        } else {
                            Button {
                                Task { await controller.refreshImages() }
                            } label: {
                                Label("Rescan Images", systemImage: "arrow.clockwise")
                            }
                            .buttonStyle(BenchSecondaryButtonStyle(tint: .teal, compact: true))

                            Button {
                                controller.selectedSection = .restoreImages
                            } label: {
                                Label("Open Restore Images", systemImage: "opticaldiscdrive.fill")
                            }
                            .buttonStyle(BenchPrimaryButtonStyle(tint: .teal, compact: true))
                        }
                    }
                    .padding(8)
                    .background(Color.orange.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                }
            } label: {
                HStack(spacing: 8) {
                    Text("Backup / Restore DMG Image & Fallback Model")
                        .font(.subheadline.weight(.semibold))
                    if let img = globalResolvedImage {
                        StatusPill(text: useManualImageOverride ? "Override: \(img.fileName)" : "Auto: \(img.displayOS)", tint: useManualImageOverride ? .orange : .green)
                    } else {
                        StatusPill(text: "No Compatible DMG", tint: .orange)
                    }
                    Spacer()
                    if !controller.auth.isAdmin {
                        Button {
                            controller.selectedSection = .restoreImages
                        } label: {
                            Label("All Restore Images (\(controller.images.count))", systemImage: "opticaldiscdrive.fill")
                        }
                        .buttonStyle(BenchSecondaryButtonStyle(tint: .teal, compact: true))
                    }
                }
            }
            .padding(4)
        }
    }

    // MARK: - 2. Safety, Verification, Handoff & QC Metadata

    private var restoreOptionsAndQCSection: some View {
        GroupBox("2. Restore Options & QC Notes") {
            VStack(alignment: .leading, spacing: 10) {
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 8) {
                    Toggle("Complete Security Erase (No Password)", isOn: $forceCompleteSecurityErase)
                        .help("Destroys FileVault-locked APFS containers and wipes partition tables before restoring. Always enabled automatically for locked disks.")
                    Toggle("Verify Checksum After Restore (Strict QA)", isOn: $verifyChecksumAfterRestore)
                        .help("Runs full ASR block verification on checksummed UDZO/ULFO images. Legacy UDRW images automatically switch to --noverify.")
                    Toggle("Auto-Eject Target Disk When Finished", isOn: $autoEjectWhenFinished)
                    Toggle("Rename Restored Volume to \"Macintosh HD\"", isOn: $renameToMacintoshHD)
                }
                .font(.subheadline)

                HStack(spacing: 10) {
                    Text("QC Notes:")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    TextField("e.g. Battery replaced, screen clean, Grade A", text: $notesInput)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                }
            }
            .padding(4)
        }
    }

    // MARK: - Action Row

    private var actionRow: some View {
        HStack(spacing: 8) {
            if hasAnyIncompatibleOSWarning {
                Label("Zero-⊘ Guard: DMG exceeds Mac's max supported macOS.", systemImage: "nosign")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.red)
                    .lineLimit(2)
            } else if hasAnyAmbiguousUnconfirmedDisk {
                Label("Confirm blank Mac model above or scan Serial to enable Restore.", systemImage: "exclamationmark.shield.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            } else if hasCapacityWarning {
                Label("Capacity Guard: Selected disk is smaller than the assigned DMG.", systemImage: "xmark.octagon.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.red)
                    .lineLimit(2)
            } else if hasLockedDiskSelected {
                Label("FileVault-locked SSD: Complete Security Erase runs automatically.", systemImage: "lock.trianglebadge.exclamationmark.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            } else if hasAnyT2Selected {
                Label("T2 Mac (TDM): Use Medium/No Security in Startup Security Utility if prompted.", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            } else if selectedDisks.isEmpty {
                Text("Select a target disk above to enable restore actions.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Label("\(selectedDisks.count) target\(selectedDisks.count == 1 ? "" : "s") ready", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
            }

            Spacer(minLength: 6)

            if controller.auth.isAdmin {
                Button {
                    showingRepairBootConfirmation = true
                } label: {
                    let count = selectedDisks.count
                    let repairLabel = controller.dryRunMode
                        ? (count > 1 ? "Sim Boot Repair (\(count))" : "Sim Boot Repair")
                        : (count > 1 ? "Repair Boot (\(count))" : "Repair Boot (5s)")
                    Label(repairLabel, systemImage: "wrench.and.screwdriver.fill")
                }
                .buttonStyle(BenchSecondaryButtonStyle(tint: .teal))
                .disabled(selectedDisks.isEmpty)
                .help("Fixes flashing '?' folder & missing Option (⌥) Boot Picker drive on 2013–2017 Intel Macs in ~5 seconds without erasing macOS.")

                Button {
                    showingAddUserSheet = true
                } label: {
                    let count = selectedDisks.count
                    let addUserLabel = controller.dryRunMode
                        ? (count > 1 ? "Sim Add User (\(count))" : "Sim Add User")
                        : (count > 1 ? "Add User (\(count))" : "Add User")
                    Label(addUserLabel, systemImage: "person.badge.plus")
                }
                .buttonStyle(BenchSecondaryButtonStyle(tint: .indigo))
                .disabled(selectedDisks.isEmpty || hasLockedDiskSelected)
                .help(hasLockedDiskSelected
                      ? "Add User requires an unlocked macOS volume and never erases drives. Unlock the drive first or use Erase & Restore."
                      : "Adds a local Administrator account (default: admin / hello) to the selected drive without erasing macOS or any files.")
            }

            Button {
                showingSysprepConfirmation = true
            } label: {
                let count = selectedDisks.count
                let sysprepLabel = controller.dryRunMode
                    ? (count > 1 ? "Sim Clean Data (\(count))" : "Sim Clean Data")
                    : (count > 1 ? "Clean User Data (\(count) → Hello)" : "Clean User Data (Sysprep → Hello)")
                Label(sysprepLabel, systemImage: "sparkles")
            }
            .buttonStyle(BenchPrimaryButtonStyle(tint: .purple))
            .disabled(selectedDisks.isEmpty || hasLockedDiskSelected)
            .help(hasLockedDiskSelected
                  ? "Clean User Data (Sysprep) requires an unlocked macOS volume. For FileVault-locked SSDs, use Complete Security Erase & Restore."
                  : "Deletes existing user accounts & home data and resets Setup Assistant to the 'Hello' screen without erasing macOS.")

            Button {
                showingEraseConfirmation = true
            } label: {
                let count = selectedDisks.count
                let labelText: String = {
                    if controller.dryRunMode {
                        return count > 1 ? "Simulate Restore (\(count))" : "Simulate Restore"
                    }
                    if hasLockedDiskSelected || forceCompleteSecurityErase {
                        return count > 1 ? "Security Erase & Restore (\(count))" : "Security Erase & Restore"
                    }
                    return count > 1 ? "Erase & Restore (\(count) Parallel)" : "Erase & Restore"
                }()
                Label(labelText, systemImage: "bolt.fill")
            }
            .buttonStyle(BenchPrimaryButtonStyle(tint: controller.dryRunMode ? .orange : .red))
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
                throughputText: job.asActiveJobState().formattedThroughput,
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
            onViewConsole: controller.auth.isAdmin ? {
                consoleExpandTrigger += 1
                withAnimation(.easeInOut(duration: 0.25)) {
                    scrollProxy.scrollTo("tdmLiveConsoleBottom", anchor: .bottom)
                }
            } : nil
        )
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
