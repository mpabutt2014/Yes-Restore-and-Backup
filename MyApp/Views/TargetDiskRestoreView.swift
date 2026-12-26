//
//  TargetDiskRestoreView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import AppKit
import SwiftUI

struct TargetDiskRestoreView: View {
    @Bindable var controller: AppController

    private var draft: TDMRestoreDraftState {
        controller.tdmDraft
    }

    @AppStorage("YesRestoreBackup.AutoSelectTDMDisks") private var autoSelectNewTDMDisks: Bool = true

    // Default model / fallback image selection
    @State private var selectedModelID: String = "MacBookPro16,1"
    @State private var useManualImageOverride: Bool = false
    @State private var manualImageID: String?
    @State private var modelSearchText: String = ""

    private enum TDMAlert: Identifiable {
        case eraseRestore(targetDiskIDs: [String])
        case sysprep(targetDiskIDs: [String])
        case repairBoot(targetDiskIDs: [String])
        case erasePanics(targetDiskIDs: [String], clearUnifiedLogs: Bool)
        case cancelJob(jobID: UUID, title: String, progressPercent: Int)

        var id: String {
            switch self {
            case .eraseRestore(let ids): return "erase-\(ids.joined(separator: ","))"
            case .sysprep(let ids): return "sysprep-\(ids.joined(separator: ","))"
            case .repairBoot(let ids): return "repair-\(ids.joined(separator: ","))"
            case .erasePanics(let ids, let clearUnified): return "panics-\(ids.joined(separator: ","))-\(clearUnified)"
            case .cancelJob(let jobID, _, _): return "cancel-\(jobID.uuidString)"
            }
        }
    }

    // Confirmation / Modal / Slot Focus UI state
    @State private var activeAlert: TDMAlert? = nil
    @State private var clearUnifiedLogsOnPanicErase: Bool = false
    @State private var showingAddUserSheet: Bool = false
    @State private var focusedBarcodeDiskID: String? = nil

    // Compact progressive-disclosure & live-scroll UI state
    @State private var showingTDMGuidePopover: Bool = false
    @State private var showFallbackModelSection: Bool = false
    @State private var consoleExpandTrigger: Int = 0
    @State private var liveTrackerScrollTrigger: Int = 0
    @State private var serialDecodeBanner: String?

    private var canLaunchInternetRecoveryRescue: Bool {
        controller.auth.hasPermission(.internetRecoveryRescue)
            && controller.auth.hasPermission(.runRestore)
    }

    private func liveIdleTDMDisks(matchingIDs ids: [String]) -> [ConnectedDiskInfo] {
        let idSet = Set(ids)
        return controller.connectedDisks.filter {
            idSet.contains($0.id)
            && $0.isTDMTargetAllowed
            && !controller.runningTargetDiskIDs.contains($0.id)
        }
    }

    private var selectedDisks: [ConnectedDiskInfo] {
        controller.externalConnectedDisks.filter {
            draft.selectedDiskIDs.contains($0.id)
            && $0.isTDMTargetAllowed
            && !controller.runningTargetDiskIDs.contains($0.id)
        }
    }

    private var activeBarcodeTargetDisk: ConnectedDiskInfo? {
        if let focused = focusedBarcodeDiskID,
           let match = selectedDisks.first(where: { $0.id == focused }) {
            return match
        }
        if let firstEmpty = selectedDisks.first(where: {
            (draft.perDiskSerialInputs[$0.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) {
            return firstEmpty
        }
        return selectedDisks.first
    }

    private var completedSafeToUnplugJobs: [ParallelJobState] {
        activeOrRecentTDMJobs.filter {
            !$0.isRunning && !$0.didFail && !controller.dismissedSafeToUnplugJobIDs.contains($0.id)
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
        let modelID = draft.perDiskModelIDs[disk.id] ?? selectedModelID
        return controller.intelModels.first { $0.modelIdentifier == modelID } ?? selectedModel
    }

    private func assignedSerial(for disk: ConnectedDiskInfo) -> String? {
        let slotRaw = draft.perDiskSerialInputs[disk.id] ?? ""
        let slotNormalized = SerialBarcodeNormalizer.normalize(slotRaw)
        if !slotNormalized.isEmpty { return slotNormalized }
        if selectedDisks.count == 1 {
            let singleNormalized = SerialBarcodeNormalizer.normalize(draft.serialInput)
            if !singleNormalized.isEmpty { return singleNormalized }
        }
        if let hint = disk.detectedSerialHint, !hint.isEmpty {
            return hint
        }
        return nil
    }

    private func slotNumber(for disk: ConnectedDiskInfo) -> Int? {
        guard let idx = controller.externalConnectedDisks.filter(\.isTDMTargetAllowed).firstIndex(where: { $0.id == disk.id }) else {
            return nil
        }
        return idx + 1
    }

    private func resolvedImageMatch(for disk: ConnectedDiskInfo) -> ResolvedImageMatch? {
        if let perDiskImgID = draft.perDiskOverrideImageIDs[disk.id],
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
        disk.requiresModelConfirmation && !draft.manuallyEditedModelDiskIDs.contains(disk.id)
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
        bodyWithRescueObservers
            .toolbar { toolbarContent }
            .sheet(isPresented: $showingAddUserSheet) {
                AddTargetUserSheet(
                    controller: controller,
                    targetDisks: selectedDisks,
                    isDryRun: controller.dryRunMode,
                    defaultAutoEject: draft.autoEjectWhenFinished
                ) { config, confirmedDisks in
                    startConfirmedAddUser(config: config, targetDiskIDs: confirmedDisks.map(\.id))
                }
            }
            .alert(
                tdmAlertTitle(for: activeAlert),
                isPresented: Binding(
                    get: { activeAlert != nil },
                    set: { if !$0 { activeAlert = nil } }
                ),
                presenting: activeAlert
            ) { alert in
                tdmAlertActions(for: alert)
            } message: { alert in
                Text(tdmAlertMessage(for: alert))
            }
    }

    private func tdmAlertTitle(for alert: TDMAlert?) -> String {
        guard let alert else { return "" }
        switch alert {
        case .eraseRestore(let ids):
            let liveDisks = liveIdleTDMDisks(matchingIDs: ids)
            return eraseAlertTitle(for: liveDisks)
        case .sysprep:
            return "Clean User Data & Sysprep to 'Hello' Screen"
        case .repairBoot:
            return "Repair Intel Boot (Embed apfs.efi + Bless Preboot)"
        case .erasePanics:
            return "Erase Kernel Panic Logs on Target Disk(s)?"
        case .cancelJob:
            return "Abort Active Target Disk Mode Restore?"
        }
    }

    @ViewBuilder
    private func tdmAlertActions(for alert: TDMAlert) -> some View {
        switch alert {
        case .eraseRestore(let ids):
            let liveDisks = liveIdleTDMDisks(matchingIDs: ids)
            Button("Cancel", role: .cancel) { activeAlert = nil }
            if !liveDisks.isEmpty {
                Button(eraseConfirmButtonTitle(for: liveDisks), role: .destructive) {
                    activeAlert = nil
                    startConfirmedTDMRestore(targetDiskIDs: ids)
                }
            }

        case .sysprep(let ids):
            let liveDisks = liveIdleTDMDisks(matchingIDs: ids).filter { !$0.isFileVaultLocked }
            Button("Cancel", role: .cancel) { activeAlert = nil }
            if !liveDisks.isEmpty {
                Button(sysprepConfirmButtonTitle(for: liveDisks), role: .destructive) {
                    activeAlert = nil
                    startConfirmedSysprep(targetDiskIDs: ids)
                }
            }

        case .repairBoot(let ids):
            let liveDisks = liveIdleTDMDisks(matchingIDs: ids)
            Button("Cancel", role: .cancel) { activeAlert = nil }
            if !liveDisks.isEmpty {
                Button(repairBootConfirmButtonTitle(for: liveDisks)) {
                    activeAlert = nil
                    startConfirmedRepairBoot(targetDiskIDs: ids)
                }
            }

        case .erasePanics(let ids, let clearUnified):
            let liveTargets = liveIdleTDMDisks(matchingIDs: ids).filter { !$0.isFileVaultLocked }
            Button("Cancel", role: .cancel) { activeAlert = nil }
            if !liveTargets.isEmpty {
                Button(controller.dryRunMode ? "Dry-Run Panic Erase" : "Erase Panic Logs", role: .destructive) {
                    activeAlert = nil
                    let confirmedTargets = liveIdleTDMDisks(matchingIDs: ids).filter { !$0.isFileVaultLocked }
                    guard !confirmedTargets.isEmpty else {
                        controller.statusBanner = "Skipped panic erase: target disk(s) became busy or disconnected."
                        return
                    }
                    Task {
                        await controller.eraseTDMPanicLogs(
                            for: confirmedTargets,
                            clearUnifiedLogs: clearUnified,
                            autoEject: false
                        )
                    }
                }
            }

        case .cancelJob(let jobID, _, _):
            Button("Keep Running (Recommended)", role: .cancel) { activeAlert = nil }
            Button("Force Cancel Job", role: .destructive) {
                activeAlert = nil
                Task { await controller.cancelJob(id: jobID) }
            }
        }
    }

    private func tdmAlertMessage(for alert: TDMAlert) -> String {
        switch alert {
        case .eraseRestore(let ids):
            let liveDisks = liveIdleTDMDisks(matchingIDs: ids)
            guard !liveDisks.isEmpty else {
                return "No eligible idle target disks remain (the disk(s) may have disconnected or started another operation)."
            }
            return confirmationAlertMessage(for: liveDisks)

        case .sysprep(let ids):
            let liveDisks = liveIdleTDMDisks(matchingIDs: ids).filter { !$0.isFileVaultLocked }
            guard !liveDisks.isEmpty else {
                return "No eligible unlocked idle target disks remain (the disk(s) may have disconnected, locked, or started another operation)."
            }
            return sysprepConfirmationMessage(for: liveDisks)

        case .repairBoot(let ids):
            let liveDisks = liveIdleTDMDisks(matchingIDs: ids)
            guard !liveDisks.isEmpty else {
                return "No eligible idle target disks remain (the disk(s) may have disconnected or started another operation)."
            }
            return repairBootConfirmationMessage(for: liveDisks)

        case .erasePanics(let ids, let clearUnified):
            let liveTargets = liveIdleTDMDisks(matchingIDs: ids).filter { !$0.isFileVaultLocked }
            guard !liveTargets.isEmpty else {
                return "No eligible unlocked idle target disks remain (the disk(s) may have disconnected or started another operation)."
            }
            return "Permanently remove kernel panic logs, ResetCounter, T2 ProxiedDevice-Bridge logs, PanicReporter staging files, and DumpPanic breadcrumbs on \(liveTargets.count) unlocked Target Disk Mode drive(s)\(clearUnified ? " — plus clear Unified Logs" : "")? macOS and user files are preserved."

        case .cancelJob(_, let title, let progressPercent):
            return "\(title) is currently running (\(progressPercent)%). Aborting mid-restore will leave the target SSD partially written and unbootable until restored again."
        }
    }

    private var bodyWithRescueObservers: some View {
        bodyWithDataObservers
            .onChange(of: controller.tdmDraft.selectedDiskIDs) { _, _ in
                if draft.serialInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && selectedDisks.isEmpty {
                    serialDecodeBanner = nil
                }
                if let focused = focusedBarcodeDiskID, !draft.selectedDiskIDs.contains(focused) {
                    focusedBarcodeDiskID = nil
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
            .onChange(of: controller.pendingBarcodeDispatch) { _, _ in
                consumePendingBarcodeIfNeeded()
            }
            .onChange(of: controller.connectedDisks) { _, newDisks in
                handleConnectedDisksChange(newDisks)
            }
            .onChange(of: controller.images) { _, newImages in
                handleImagesChange(newImages)
            }
            .onChange(of: modelSearchText) { _, newQuery in
                handleModelSearchChange(newQuery)
            }
            .onChange(of: controller.tdmDraft.serialInput) { _, newSerial in
                handleSerialInputChange(newSerial)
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
                    if !completedSafeToUnplugJobs.isEmpty {
                        ForEach(completedSafeToUnplugJobs.prefix(3)) { job in
                            tdmSafeToUnplugCard(for: job)
                        }
                    }
                    if !activeOrRecentTDMJobs.isEmpty {
                        liveRestoreActivityHero(scrollProxy: scrollProxy)
                    }
                    diskSelectionSection
                    if controller.auth.canErasePanicLogs {
                        tdmPanicLogEraserSection
                    }
                    restoreOptionsAndQCSection
                    if !selectedDisks.isEmpty {
                        preRestoreDiffSummaryTable
                    }
                    modelAndImageSection
                    if controller.auth.hasPermission(.liveConsole) {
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
            if canLaunchInternetRecoveryRescue {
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
            }

            Button {
                showingTDMGuidePopover.toggle()
            } label: {
                Label("TDM Guide", systemImage: "questionmark.circle")
            }
            .help("How to enter Target Disk Mode & cable/FileVault tips")
            .popover(isPresented: $showingTDMGuidePopover, arrowEdge: .bottom) {
                tdmQuickGuidePopoverContent
            }

            if controller.auth.hasPermission(.settingsAndBenchConfig) {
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

    private func eraseAlertTitle(for disks: [ConnectedDiskInfo]) -> String {
        let hasLocked = disks.contains(where: \.isFileVaultLocked)
        return (hasLocked || draft.forceCompleteSecurityErase)
            ? "Locked SSD — Confirm Complete Security Erase & Restore"
            : "Confirm Destructive Erase & Restore"
    }

    private func eraseConfirmButtonTitle(for disks: [ConnectedDiskInfo]) -> String {
        let count = disks.count
        let hasLocked = disks.contains(where: \.isFileVaultLocked)
        if controller.dryRunMode {
            return "Run Dry-Run Simulation (\(count))"
        }
        if hasLocked || draft.forceCompleteSecurityErase {
            return "Complete Security Erase & Restore (\(count))"
        }
        return count == 1 ? "Erase & Restore Now" : "Erase & Restore \(count) Macs"
    }

    private func sysprepConfirmButtonTitle(for disks: [ConnectedDiskInfo]) -> String {
        let count = disks.count
        if controller.dryRunMode {
            return "Simulate Clean Sysprep (\(count))"
        }
        return count == 1 ? "Clean User Data & Sysprep (Now)" : "Clean User Data & Sysprep (\(count) Macs)"
    }

    private func repairBootConfirmButtonTitle(for disks: [ConnectedDiskInfo]) -> String {
        let count = disks.count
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
        consumePendingBarcodeIfNeeded()
    }

    private func consumePendingBarcodeIfNeeded() {
        guard let raw = controller.consumePendingBarcode(for: .tdmRestore) else { return }
        let normalized = SerialBarcodeNormalizer.normalize(raw)
        guard !normalized.isEmpty else { return }

        if selectedDisks.count > 1, let target = activeBarcodeTargetDisk {
            draft.perDiskSerialInputs[target.id] = normalized
            let slotPrefix = slotNumber(for: target).map { "Slot \($0) (\(target.deviceIdentifier))" } ?? target.deviceIdentifier
            serialDecodeBanner = "Paired Serial \(normalized) → \(slotPrefix)"
            decodeAndApplySerial(normalized, targetDisk: target)
            if let nextUnpaired = selectedDisks.first(where: {
                $0.id != target.id && (draft.perDiskSerialInputs[$0.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }) {
                focusedBarcodeDiskID = nextUnpaired.id
            } else {
                focusedBarcodeDiskID = target.id
            }
        } else {
            draft.serialInput = normalized
            if let only = selectedDisks.first {
                draft.perDiskSerialInputs[only.id] = normalized
            }
            decodeAndApplySerial(normalized, targetDisk: selectedDisks.first)
        }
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
        draft.selectedDiskIDs.insert(disk.id)
        if let modelID, !modelID.isEmpty,
           controller.intelModels.contains(where: { $0.modelIdentifier == modelID }) {
            draft.perDiskModelIDs[disk.id] = modelID
            draft.manuallyEditedModelDiskIDs.insert(disk.id)
            selectedModelID = modelID
        }
    }

    private func handleConnectedDisksChange(_ newDisks: [ConnectedDiskInfo]) {
        let validIDs = Set(newDisks.filter { $0.isTDMTargetAllowed && !controller.runningTargetDiskIDs.contains($0.id) }.map(\.id))
        draft.selectedDiskIDs.formIntersection(validIDs)
        draft.perDiskModelIDs = draft.perDiskModelIDs.filter { validIDs.contains($0.key) }
        draft.perDiskOverrideImageIDs = draft.perDiskOverrideImageIDs.filter { validIDs.contains($0.key) }
        draft.perDiskSerialInputs = draft.perDiskSerialInputs.filter { validIDs.contains($0.key) }
        draft.perDiskIntakeScorecards = draft.perDiskIntakeScorecards.filter { validIDs.contains($0.key) }
        draft.manuallyEditedModelDiskIDs.formIntersection(validIDs)
        draft.knownAutoHandledDiskIDs.formIntersection(validIDs)
        applyAutomaticTDMDetection(for: controller.externalConnectedDisks)
    }

    private func handleImagesChange(_ newImages: [OSImageItem]) {
        let validImageIDs = Set(newImages.map(\.id))
        if let manualID = manualImageID, !validImageIDs.contains(manualID) {
            manualImageID = nil
        }
        draft.perDiskOverrideImageIDs = draft.perDiskOverrideImageIDs.filter { $0.value.isEmpty || validImageIDs.contains($0.value) }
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
                draft.perDiskModelIDs[disk.id] = exact.modelIdentifier
                draft.manuallyEditedModelDiskIDs.insert(disk.id)
                controller.rememberConfirmedTDMModel(exact.modelIdentifier, for: disk)
            }
        }
    }

    private func handleSerialInputChange(_ rawSerial: String) {
        let normalized = SerialBarcodeNormalizer.normalize(rawSerial)
        if normalized.isEmpty {
            if selectedDisks.count <= 1 {
                serialDecodeBanner = nil
            }
            return
        }
        // Auto-strip leading 'S' box barcode prefix inline (e.g. 13-char SC02... -> 12-char C02...)
        let rawUpper = rawSerial.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if rawUpper != normalized, SerialBarcodeNormalizer.isPlausibleAppleSerial(normalized) {
            draft.serialInput = normalized
        }
        if selectedDisks.count == 1, let only = selectedDisks.first {
            if draft.perDiskSerialInputs[only.id] != normalized {
                draft.perDiskSerialInputs[only.id] = normalized
            }
        }
        decodeAndApplySerial(normalized, targetDisk: activeBarcodeTargetDisk)
    }

    private func handlePerDiskSerialInputChange(_ rawSerial: String, for disk: ConnectedDiskInfo) {
        let normalized = SerialBarcodeNormalizer.normalize(rawSerial)
        let rawUpper = rawSerial.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if rawUpper != normalized, SerialBarcodeNormalizer.isPlausibleAppleSerial(normalized) {
            draft.perDiskSerialInputs[disk.id] = normalized
        } else {
            draft.perDiskSerialInputs[disk.id] = rawSerial
        }
        if selectedDisks.count == 1, draft.serialInput != normalized {
            draft.serialInput = normalized
        }
        if !normalized.isEmpty {
            decodeAndApplySerial(normalized, targetDisk: disk)
        }
    }

    private func decodeAndApplySerial(_ normalized: String, targetDisk: ConnectedDiskInfo?) {
        guard normalized.count == 12,
              IntelSerialModelDecoder.extractIntelEEEECode(from: normalized) != nil else {
            return
        }
        let diskID = targetDisk?.id
        Task {
            guard let hit = await controller.decodeIntelSerialToModel(normalized) else { return }
            let aNum = IntelTDMModelDetector.aNumber(forModelIdentifier: hit.modelID) ?? ""
            let aSuffix = aNum.isEmpty ? "" : " (\(aNum))"
            if let diskID, let disk = selectedDisks.first(where: { $0.id == diskID }) {
                let currentSlot = SerialBarcodeNormalizer.normalize(draft.perDiskSerialInputs[diskID] ?? draft.serialInput)
                guard currentSlot == normalized else { return }
                let slotTag = slotNumber(for: disk).map { "Slot \($0) (\(disk.deviceIdentifier)) → " } ?? ""
                serialDecodeBanner = "Auto-decoded \(slotTag)\(hit.modelID)\(aSuffix) • \(hit.source)"
                if selectedDisks.count == 1 {
                    selectedModelID = hit.modelID
                }
                if disk.detectedModelHint == nil {
                    draft.perDiskModelIDs[disk.id] = hit.modelID
                    draft.manuallyEditedModelDiskIDs.insert(disk.id)
                    controller.rememberConfirmedTDMModel(hit.modelID, for: disk, serial: normalized)
                }
            } else {
                guard SerialBarcodeNormalizer.normalize(draft.serialInput) == normalized else { return }
                selectedModelID = hit.modelID
                serialDecodeBanner = "Auto-decoded from Serial: \(hit.modelID)\(aSuffix) • \(hit.source)"
                for disk in selectedDisks where disk.detectedModelHint == nil {
                    draft.perDiskModelIDs[disk.id] = hit.modelID
                    draft.manuallyEditedModelDiskIDs.insert(disk.id)
                    controller.rememberConfirmedTDMModel(hit.modelID, for: disk, serial: normalized)
                }
            }
        }
    }

    private func startConfirmedTDMRestore(targetDiskIDs: [String]) {
        let targets = liveIdleTDMDisks(matchingIDs: targetDiskIDs)
        guard !targets.isEmpty else {
            controller.statusBanner = "Skipped restore: selected disk(s) became busy or disconnected."
            return
        }
        let assignments = buildTargetAssignments(for: targets)
        let options = TDMRestoreOptions(
            verifyChecksum: draft.verifyChecksumAfterRestore,
            autoEject: draft.autoEjectWhenFinished,
            renameToMacintoshHD: draft.renameToMacintoshHD,
            notes: draft.notesInput
        )
        // Snapshot per-disk intake QC scorecards before clearing draft state (M-26)
        var qcSnapshots: [String: HardwareQCSnapshot] = [:]
        for assignment in assignments {
            let disk = assignment.disk
            if let intake = draft.perDiskIntakeScorecards[disk.id] {
                qcSnapshots[disk.id] = HardwareQCSnapshot(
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
        draft.selectedDiskIDs.removeAll()
        draft.perDiskModelIDs.removeAll()
        draft.perDiskOverrideImageIDs.removeAll()
        draft.perDiskSerialInputs.removeAll()
        draft.perDiskIntakeScorecards.removeAll()
        draft.manuallyEditedModelDiskIDs.removeAll()
        draft.serialInput = ""
        draft.notesInput = ""
        focusedBarcodeDiskID = nil
        liveTrackerScrollTrigger += 1
        Task {
            await controller.runParallelTDMRestores(
                assignments: assignments,
                options: options,
                hardwareQCSnapshots: qcSnapshots
            )
        }
    }

    private func startConfirmedSysprep(targetDiskIDs: [String]) {
        let targets = liveIdleTDMDisks(matchingIDs: targetDiskIDs).filter { !$0.isFileVaultLocked }
        guard !targets.isEmpty else {
            controller.statusBanner = "Skipped Clean User Data: selected disk(s) became busy, locked, or disconnected."
            return
        }
        let ejectAfter = draft.autoEjectWhenFinished
        draft.selectedDiskIDs.removeAll()
        draft.perDiskModelIDs.removeAll()
        draft.perDiskOverrideImageIDs.removeAll()
        draft.perDiskSerialInputs.removeAll()
        draft.perDiskIntakeScorecards.removeAll()
        draft.manuallyEditedModelDiskIDs.removeAll()
        focusedBarcodeDiskID = nil
        liveTrackerScrollTrigger += 1
        Task {
            await controller.runTargetDiskSysprep(
                disks: targets,
                autoEject: ejectAfter
            )
        }
    }

    private func startConfirmedRepairBoot(targetDiskIDs: [String]) {
        let targets = liveIdleTDMDisks(matchingIDs: targetDiskIDs)
        guard !targets.isEmpty else {
            controller.statusBanner = "Skipped Repair Boot: selected disk(s) became busy or disconnected."
            return
        }
        let ejectAfter = draft.autoEjectWhenFinished
        draft.selectedDiskIDs.removeAll()
        draft.perDiskModelIDs.removeAll()
        draft.perDiskOverrideImageIDs.removeAll()
        draft.perDiskSerialInputs.removeAll()
        draft.perDiskIntakeScorecards.removeAll()
        draft.manuallyEditedModelDiskIDs.removeAll()
        focusedBarcodeDiskID = nil
        liveTrackerScrollTrigger += 1
        Task {
            for disk in targets {
                await controller.repairIntelBoot(disk: disk, autoEject: ejectAfter)
            }
        }
    }

    private func startConfirmedAddUser(config: TargetUserProvisioningConfig, targetDiskIDs: [String]) {
        let targets = liveIdleTDMDisks(matchingIDs: targetDiskIDs).filter { !$0.isFileVaultLocked }
        guard !targets.isEmpty else {
            controller.statusBanner = "Skipped Add User: selected disk(s) became busy, locked, or disconnected."
            return
        }
        draft.selectedDiskIDs.removeAll()
        draft.perDiskModelIDs.removeAll()
        draft.perDiskOverrideImageIDs.removeAll()
        draft.perDiskSerialInputs.removeAll()
        draft.perDiskIntakeScorecards.removeAll()
        draft.manuallyEditedModelDiskIDs.removeAll()
        focusedBarcodeDiskID = nil
        liveTrackerScrollTrigger += 1
        Task {
            await controller.runTargetDiskAddUser(
                disks: targets,
                config: config
            )
        }
    }

    private func buildTargetAssignments(for disks: [ConnectedDiskInfo]) -> [TDMTargetAssignment] {
        return disks.map { disk in
            let model = assignedModel(for: disk)
            let explicitOverride: OSImageItem? = {
                if let perDiskImgID = draft.perDiskOverrideImageIDs[disk.id],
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
                serialOverride: assignedSerial(for: disk),
                forceEraseLocked: draft.forceCompleteSecurityErase || disk.isFileVaultLocked
            )
        }
    }

    private func confirmationAlertMessage(for disks: [ConnectedDiskInfo]) -> String {
        let prefix = controller.dryRunMode ? "[DRY-RUN SIMULATION] " : ""
        let targetLines = disks.map { disk -> String in
            let modelLabel = assignedModel(for: disk)?.modelIdentifier ?? "Manual"
            let imgLabel = resolvedImage(for: disk)?.fileName ?? "Unknown DMG"
            let snTag = assignedSerial(for: disk).map { " • SN: \($0)" } ?? ""
            return "• \(disk.deviceNode) (\(disk.mediaName) — \(disk.formattedSize)) → \(modelLabel)\(snTag) [\(imgLabel)]"
        }.joined(separator: "\n")

        var notices: [String] = []
        if disks.count > 1 && !controller.dryRunMode {
            if controller.isZeroPromptAccessActive {
                notices.append("Zero-Prompt Active — No Password Required: All \(disks.count) parallel restores will run automatically without prompting for an Administrator password.")
            } else {
                notices.append("SINGLE ADMIN PROMPT: All \(disks.count) parallel restores will authorize together with one macOS Administrator password prompt.")
            }
        }
        if disks.contains(where: \.isFileVaultLocked) || draft.forceCompleteSecurityErase {
            notices.append("SECURITY COMPLETE ERASE: No password or FileVault Recovery Key is required. Locked APFS containers and partition tables will be wiped cleanly before restoring macOS.")
        }
        if draft.verifyChecksumAfterRestore {
            notices.append("CHECKSUM VERIFICATION ENABLED: Apple ASR will verify the full image checksum after block copy (slower, strict QA).")
        }
        if disks.contains(where: \.hasSMARTWarning) {
            notices.append("WARNING: At least one selected SSD reports a SMART failure.")
        }
        if disks.contains(where: \.hasMDMProfile) {
            notices.append("NOTICE: MDM/DEP enrollment markers were detected on a selected disk.")
        }

        let extra = notices.isEmpty ? "" : "\n\n" + notices.joined(separator: "\n\n")
        return "\(prefix)This will ERASE and restore:\n\(targetLines)\(extra)"
    }

    private func repairBootConfirmationMessage(for disks: [ConnectedDiskInfo]) -> String {
        let prefix = controller.dryRunMode ? "[DRY-RUN SIMULATION] " : ""
        let targetLines = disks.map { disk in
            "• \(disk.deviceNode) (\(disk.mediaName) — \(disk.formattedSize))"
        }.joined(separator: "\n")
        return """
        \(prefix)Non-destructively extracts Apple's signed apfs.efi from the restored macOS volume, blesses Preboot with --noapfsdriver, embeds the APFS EFI Jumpstart record into the container superblock, and verifies with fsck_apfs — fixing flashing '?' folder & empty Option (⌥) boot menu on 2013–2017 Intel Macs in ~5 seconds without re-copying macOS:

        \(targetLines)
        """
    }

    private func sysprepConfirmationMessage(for disks: [ConnectedDiskInfo]) -> String {
        let prefix = controller.dryRunMode ? "[DRY-RUN SIMULATION] " : ""
        let targetLines = disks.map { disk in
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
            if canLaunchInternetRecoveryRescue && controller.internetRecoveryRescue.isActive {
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

            if controller.auth.canManagePermissionsAndUpdates && !fdaGranted {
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

            if controller.auth.canAccess(.permissions) && !controller.isZeroPromptAccessActive {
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
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        diskSelectionHeaderTitle
                        Spacer(minLength: 6)
                        diskSelectionHeaderControls
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        diskSelectionHeaderTitle
                        HStack(spacing: 8) {
                            diskSelectionHeaderControls
                            Spacer()
                        }
                    }
                }
                .padding(.bottom, 2)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        quickIdentifySearchField
                        quickSerialInputField
                            .frame(maxWidth: 220)
                        quickIdentifyActionButtons
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            quickIdentifySearchField
                            quickSerialInputField
                                .frame(maxWidth: 220)
                        }
                        HStack(spacing: 8) {
                            quickIdentifyActionButtons
                            Spacer()
                        }
                    }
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
                        diskSlotCard(disk)
                    }
                }
            }
            .padding(4)
        }
    }

    private var diskSelectionHeaderTitle: some View {
        HStack(spacing: 8) {
            Text("1. Select Target Disk(s)")
                .font(.headline)
            StatusPill(text: "Host Mac Protected", icon: "lock.shield.fill", tint: .green)
        }
    }

    @ViewBuilder
    private var diskSelectionHeaderControls: some View {
        if canLaunchInternetRecoveryRescue {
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
        }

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
        if !draft.selectedDiskIDs.isEmpty {
            Button("Clear") {
                draft.selectedDiskIDs.removeAll()
                focusedBarcodeDiskID = nil
            }
            .buttonStyle(BenchSecondaryButtonStyle(tint: .secondary, compact: true))
        }
    }

    private var quickIdentifySearchField: some View {
        TextField("Quick Identify: Type A-Number (A2179) or Model (MacBookAir9,1)…", text: $modelSearchText)
            .textFieldStyle(.roundedBorder)
            .controlSize(.small)
    }

    private var quickSerialInputField: some View {
        let multiPlaceholder: String = {
            if selectedDisks.count > 1, let target = activeBarcodeTargetDisk, let slot = slotNumber(for: target) {
                return "Scan → Slot \(slot) (\(target.deviceIdentifier))…"
            }
            return "Scan Serial / SC02… Box Barcode"
        }()
        return TextField(multiPlaceholder, text: Binding(
            get: {
                if selectedDisks.count > 1, let target = activeBarcodeTargetDisk {
                    return draft.perDiskSerialInputs[target.id] ?? ""
                }
                return draft.serialInput
            },
            set: { newVal in
                if selectedDisks.count > 1, let target = activeBarcodeTargetDisk {
                    handlePerDiskSerialInputChange(newVal, for: target)
                } else {
                    draft.serialInput = newVal
                }
            }
        ))
        .textFieldStyle(.roundedBorder)
        .controlSize(.small)
    }

    @ViewBuilder
    private var quickIdentifyActionButtons: some View {
        Button {
            controller.isBarcodeScannerPresented = true
        } label: {
            if selectedDisks.count > 1, let target = activeBarcodeTargetDisk, let slot = slotNumber(for: target) {
                Label("Scan → Slot \(slot)", systemImage: "barcode.viewfinder")
            } else {
                Label("Scan (⌘B)", systemImage: "barcode.viewfinder")
            }
        }
        .buttonStyle(BenchSecondaryButtonStyle(tint: .blue, compact: true))
        .help("Fast Barcode Serial Entry (⌘B) — auto-strips Apple box 'S' prefix & pairs to the active Mac slot")

        Button {
            Task {
                if let hit = await controller.probeBlankT2ModelViaUSB() {
                    selectedModelID = hit.modelID
                    for disk in selectedDisks {
                        draft.perDiskModelIDs[disk.id] = hit.modelID
                        draft.manuallyEditedModelDiskIDs.insert(disk.id)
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

    private func diskSlotCard(_ disk: ConnectedDiskInfo) -> some View {
        let isBusy = controller.runningTargetDiskIDs.contains(disk.id)
        let isSelected = draft.selectedDiskIDs.contains(disk.id)
        let canSelect = disk.isTDMTargetAllowed && !isBusy
        let diskImage = isSelected ? resolvedImage(for: disk) : nil
        let tooSmall = isSelected && isCapacityTooSmall(disk: disk, image: diskImage)
        let slotNum = slotNumber(for: disk)
        let isBarcodeSlotTarget = isSelected && (activeBarcodeTargetDisk?.id == disk.id)
        let effectiveSerial = assignedSerial(for: disk)

        return VStack(alignment: .leading, spacing: 6) {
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

                    VStack(alignment: .leading, spacing: 4) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 6) {
                                diskHeaderTitleAndBadges(disk: disk, slotNum: slotNum, isBusy: isBusy, tooSmall: tooSmall, effectiveSerial: effectiveSerial)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    if let slotNum {
                                        badge("SLOT \(slotNum)", color: isSelected ? .blue : .secondary)
                                    }
                                    Text("\(disk.deviceNode) — \(disk.mediaName)")
                                        .font(.subheadline.weight(.semibold))
                                }
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 6, alignment: .leading)], alignment: .leading, spacing: 4) {
                                    diskStatusBadgesOnly(disk: disk, isBusy: isBusy, tooSmall: tooSmall, effectiveSerial: effectiveSerial)
                                }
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

            // Inline Per-Disk Model, Image & Per-Slot Barcode Pairing (Mixed-Model Parallel Restore)
            if isSelected && !isBusy {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            diskModelPickerRow(for: disk)
                            diskImagePickerRow(for: disk)
                            Spacer(minLength: 4)
                            diskResolvedImageBadge(for: disk, tooSmall: tooSmall)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 10) {
                                diskModelPickerRow(for: disk)
                                Spacer(minLength: 4)
                                diskResolvedImageBadge(for: disk, tooSmall: tooSmall)
                            }
                            HStack(spacing: 10) {
                                diskImagePickerRow(for: disk)
                                Spacer()
                            }
                        }
                    }

                    // Per-Slot Serial / Barcode Pairing Row (always enabled even in multi-Mac batches)
                    HStack(spacing: 8) {
                        Text("Slot Serial:")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        TextField(
                            "Scan or type Serial for \(disk.deviceIdentifier) (auto-strips SC02…)…",
                            text: Binding(
                                get: { draft.perDiskSerialInputs[disk.id] ?? "" },
                                set: { handlePerDiskSerialInputChange($0, for: disk) }
                            )
                        )
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .font(.caption.monospaced())
                        .frame(maxWidth: 250)

                        if selectedDisks.count > 1 {
                            Button {
                                focusedBarcodeDiskID = disk.id
                            } label: {
                                Label(
                                    isBarcodeSlotTarget ? "⌘B Scan Target" : "Target for ⌘B",
                                    systemImage: isBarcodeSlotTarget ? "barcode.viewfinder" : "scope"
                                )
                            }
                            .buttonStyle(BenchSecondaryButtonStyle(tint: isBarcodeSlotTarget ? .blue : .secondary, compact: true))
                            .help("Assign the next ⌘B scanned barcode directly to this disk slot.")
                        }

                        Spacer()
                    }

                    // F5 Hardware Intake Scorecard (Grade, Keyboard, Display, Ports, MDM, Activation Lock, Notes)
                    diskIntakeScorecardRow(for: disk)
                }
                .padding(.leading, 26)

                diskBlankDiagnosticAndGuardRows(for: disk)
            }
        }
        .padding(8)
        .background(isSelected ? Color.accentColor.opacity(0.10) : Color.clear)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(
                    isBarcodeSlotTarget && selectedDisks.count > 1 ? Color.blue.opacity(0.55) : Color.clear,
                    lineWidth: 1.25
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder
    private func diskHeaderTitleAndBadges(disk: ConnectedDiskInfo, slotNum: Int?, isBusy: Bool, tooSmall: Bool, effectiveSerial: String?) -> some View {
        if let slotNum {
            badge("SLOT \(slotNum)", color: draft.selectedDiskIDs.contains(disk.id) ? .blue : .secondary)
        }
        Text("\(disk.deviceNode) — \(disk.mediaName)")
            .font(.subheadline.weight(.semibold))
        diskStatusBadgesOnly(disk: disk, isBusy: isBusy, tooSmall: tooSmall, effectiveSerial: effectiveSerial)
    }

    @ViewBuilder
    private func diskStatusBadgesOnly(disk: ConnectedDiskInfo, isBusy: Bool, tooSmall: Bool, effectiveSerial: String?) -> some View {
        if let portLabel = controller.displayPortLabel(forDiskOrECID: disk.id), !portLabel.isEmpty {
            badge(portLabel, color: .teal)
        }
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
        if let sn = effectiveSerial, !sn.isEmpty {
            badge("SN: \(sn)", color: .teal)
        }
    }

    private func intakeScorecardBinding(for diskID: String) -> Binding<HardwareIntakeScorecard> {
        Binding(
            get: { draft.perDiskIntakeScorecards[diskID] ?? HardwareIntakeScorecard() },
            set: { draft.perDiskIntakeScorecards[diskID] = $0 }
        )
    }

    private func diskIntakeScorecardRow(for disk: ConnectedDiskInfo) -> some View {
        let scorecard = draft.perDiskIntakeScorecards[disk.id] ?? HardwareIntakeScorecard()
        let binding = intakeScorecardBinding(for: disk.id)
        let mdmEnrolledBinding = Binding<Bool>(
            get: { scorecard.mdmStatus == "MDM Enrolled" },
            set: { isEnrolled in
                var updated = draft.perDiskIntakeScorecards[disk.id] ?? HardwareIntakeScorecard()
                updated.mdmStatus = isEnrolled ? "MDM Enrolled" : "Clean"
                draft.perDiskIntakeScorecards[disk.id] = updated
            }
        )
        let activationLockBinding = Binding<Bool>(
            get: { scorecard.activationLockStatus == "Locked" },
            set: { isLocked in
                var updated = draft.perDiskIntakeScorecards[disk.id] ?? HardwareIntakeScorecard()
                updated.activationLockStatus = isLocked ? "Locked" : "Off"
                draft.perDiskIntakeScorecards[disk.id] = updated
            }
        )

        return VStack(alignment: .leading, spacing: 6) {
            FlowLayout(spacing: 8, lineSpacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: "checklist")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text("Intake QC:")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                }

                Picker("Grade", selection: Binding(
                    get: { scorecard.cosmeticGrade },
                    set: { grade in
                        var updated = draft.perDiskIntakeScorecards[disk.id] ?? HardwareIntakeScorecard()
                        updated.cosmeticGrade = grade
                        draft.perDiskIntakeScorecards[disk.id] = updated
                    }
                )) {
                    ForEach(HardwareGrade.allCases) { grade in
                        Text(grade == .ungraded ? "Grade —" : grade.rawValue).tag(grade)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.mini)
                .frame(maxWidth: 230)
                .accessibilityLabel("Cosmetic Grade for \(disk.deviceIdentifier)")

                Toggle("Keyboard", isOn: binding.keyboardOK)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .font(.caption)

                Toggle("Display", isOn: binding.displayOK)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .font(.caption)

                Toggle("Ports", isOn: binding.portsOK)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .font(.caption)

                Toggle("MDM Enrolled", isOn: mdmEnrolledBinding)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .font(.caption)
                    .foregroundStyle(scorecard.mdmStatus == "MDM Enrolled" ? .orange : .primary)

                Toggle("Activation Lock", isOn: activationLockBinding)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .font(.caption)
                    .foregroundStyle(scorecard.activationLockStatus == "Locked" ? .red : .primary)
            }

            HStack(spacing: 8) {
                TextField("Short intake note (scratches, battery, missing keys…)", text: binding.notes)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .font(.caption)
                    .frame(maxWidth: 380)

                if !scorecard.compactSummary.isEmpty {
                    StatusPill(
                        text: scorecard.compactSummary,
                        tint: (scorecard.activationLockStatus == "Locked" || !scorecard.keyboardOK || !scorecard.displayOK || !scorecard.portsOK)
                            ? .orange
                            : .teal
                    )
                }
                Spacer(minLength: 0)
            }
        }
        .padding(8)
        .background(Color.secondary.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
    }

    private func diskModelPickerRow(for disk: ConnectedDiskInfo) -> some View {
        HStack(spacing: 6) {
            Text("Model:")
                .font(.caption.bold())
                .foregroundStyle(.secondary)
            Picker("Disk Model", selection: Binding(
                get: { draft.perDiskModelIDs[disk.id] ?? selectedModelID },
                set: {
                    draft.perDiskModelIDs[disk.id] = $0
                    draft.manuallyEditedModelDiskIDs.insert(disk.id)
                    controller.rememberConfirmedTDMModel($0, for: disk)
                }
            )) {
                ForEach(controller.intelModels) { model in
                    Text("\(model.modelIdentifier) — \(model.marketingName) (\(model.latestOSLabel))")
                        .tag(model.modelIdentifier)
                }
            }
            .labelsHidden()
            .accessibilityLabel("Target Mac Model for \(disk.deviceIdentifier)")
            .controlSize(.small)
            .frame(maxWidth: 300)
        }
    }

    private func diskImagePickerRow(for disk: ConnectedDiskInfo) -> some View {
        HStack(spacing: 6) {
            Text("Image:")
                .font(.caption.bold())
                .foregroundStyle(.secondary)
            Picker("Disk Image", selection: Binding(
                get: { draft.perDiskOverrideImageIDs[disk.id] ?? "" },
                set: { draft.perDiskOverrideImageIDs[disk.id] = $0 }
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
            .accessibilityLabel("Restore DMG Image for \(disk.deviceIdentifier)")
            .controlSize(.small)
            .frame(maxWidth: 250)
        }
    }

    @ViewBuilder
    private func diskDetectionBadge(for disk: ConnectedDiskInfo) -> some View {
        if let hint = disk.detectedModelHint {
            let aTag = IntelTDMModelDetector.aNumber(forModelIdentifier: hint).map { " (\($0))" } ?? ""
            let srcSuffix = disk.detectedModelSource.map { " • \($0)" } ?? ""
            badge("Verified: \(hint)\(aTag)\(srcSuffix)", color: .green)
        } else if draft.manuallyEditedModelDiskIDs.contains(disk.id),
                  let chosen = draft.perDiskModelIDs[disk.id] {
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
                    draft.perDiskOverrideImageIDs[disk.id] = ""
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
                            draft.perDiskModelIDs[disk.id] = branch.representativeModelID
                            draft.manuallyEditedModelDiskIDs.insert(disk.id)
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
        draft.selectedDiskIDs.insert(disk.id)
        if draft.perDiskModelIDs[disk.id] == nil {
            if let hint = disk.detectedModelHint,
               controller.intelModels.contains(where: { $0.modelIdentifier == hint }) {
                draft.perDiskModelIDs[disk.id] = hint
                if draft.selectedDiskIDs.count == 1 {
                    selectedModelID = hint
                }
            } else if let firstCandidate = disk.narrowedCandidateModelIDs.first,
                      controller.intelModels.contains(where: { $0.modelIdentifier == firstCandidate }) {
                draft.perDiskModelIDs[disk.id] = firstCandidate
                if draft.selectedDiskIDs.count == 1 {
                    selectedModelID = firstCandidate
                }
            } else {
                draft.perDiskModelIDs[disk.id] = selectedModelID
            }
        }
        if let sn = disk.detectedSerialHint, !sn.isEmpty {
            if (draft.perDiskSerialInputs[disk.id] ?? "").isEmpty {
                draft.perDiskSerialInputs[disk.id] = sn
            }
            if draft.selectedDiskIDs.count == 1 && draft.serialInput.isEmpty {
                draft.serialInput = sn
            }
        }
    }

    private func toggleDiskSelection(_ disk: ConnectedDiskInfo) {
        if draft.selectedDiskIDs.contains(disk.id) {
            draft.selectedDiskIDs.remove(disk.id)
            draft.knownAutoHandledDiskIDs.insert(disk.id)
            if focusedBarcodeDiskID == disk.id {
                focusedBarcodeDiskID = nil
            }
        } else {
            selectDisk(disk)
        }
    }

    private func applyAutomaticTDMDetection(for disks: [ConnectedDiskInfo]) {
        let eligible = disks.filter { $0.isTDMTargetAllowed && !controller.runningTargetDiskIDs.contains($0.id) }
        for disk in eligible {
            // Auto-assign detected Intel model unless technician manually edited this disk's model
            if !draft.manuallyEditedModelDiskIDs.contains(disk.id) {
                if let hint = disk.detectedModelHint,
                   controller.intelModels.contains(where: { $0.modelIdentifier == hint }) {
                    draft.perDiskModelIDs[disk.id] = hint
                } else if disk.detectionConfidenceTier == .hardwareUniformOS,
                          let firstCandidate = disk.narrowedCandidateModelIDs.first,
                          controller.intelModels.contains(where: { $0.modelIdentifier == firstCandidate }) {
                    draft.perDiskModelIDs[disk.id] = firstCandidate
                }
            }

            // Auto-select newly plugged Thunderbolt TDM Macs when Auto-Select is enabled
            if autoSelectNewTDMDisks && disk.isThunderbolt && !draft.knownAutoHandledDiskIDs.contains(disk.id) {
                draft.knownAutoHandledDiskIDs.insert(disk.id)
                selectDisk(disk)
                showingTDMGuidePopover = false
            }
        }

        // Keep default model picker & serial synced when a single auto-detected TDM disk is selected
        if selectedDisks.count == 1, let only = selectedDisks.first {
            if let assigned = draft.perDiskModelIDs[only.id],
               controller.intelModels.contains(where: { $0.modelIdentifier == assigned }) {
                selectedModelID = assigned
            }
            if draft.serialInput.isEmpty {
                let slotSN = draft.perDiskSerialInputs[only.id] ?? only.detectedSerialHint ?? ""
                if !slotSN.isEmpty {
                    draft.serialInput = slotSN
                }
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
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        fallbackModelSearchAndPicker
                        fallbackModelActionButtons
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            fallbackModelSearchAndPicker
                        }
                        HStack(spacing: 8) {
                            fallbackModelActionButtons
                            Spacer()
                        }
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
                            controller.auth.canManageBackupAndLibrary
                                ? "No compatible .dmg found in \(controller.activeDrivePath)/imgs for this Intel model. Download or capture one in Backup & Images."
                                : "No compatible .dmg found on the bench drive for this Intel model. Rescan images or check Restore Images."
                        )
                            .font(.caption)
                        Spacer()
                        if controller.auth.canManageBackupAndLibrary {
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

                            if controller.auth.canAccess(.restoreImages) {
                                Button {
                                    controller.selectedSection = .restoreImages
                                } label: {
                                    Label("Open Restore Images", systemImage: "opticaldiscdrive.fill")
                                }
                                .buttonStyle(BenchPrimaryButtonStyle(tint: .teal, compact: true))
                            }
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
                    if !controller.auth.canManageBackupAndLibrary && controller.auth.canAccess(.restoreImages) {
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

    @ViewBuilder
    private var fallbackModelSearchAndPicker: some View {
        TextField("Enter bottom-case A-Number (e.g. A2179, A2141) or Model (MacBookAir9,1)…", text: $modelSearchText)
            .textFieldStyle(.roundedBorder)
        Picker("Model", selection: $selectedModelID) {
            ForEach(filteredModels) { model in
                Text("\(model.modelIdentifier) — \(model.marketingName) (\(model.latestOSLabel))")
                    .tag(model.modelIdentifier)
            }
        }
        .labelsHidden()
        .accessibilityLabel("Fallback Intel Mac Model")
    }

    @ViewBuilder
    private var fallbackModelActionButtons: some View {
        Button {
            Task {
                if let hit = await controller.probeBlankT2ModelViaUSB() {
                    selectedModelID = hit.modelID
                    for disk in selectedDisks {
                        draft.perDiskModelIDs[disk.id] = hit.modelID
                        draft.manuallyEditedModelDiskIDs.insert(disk.id)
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
                    draft.perDiskModelIDs[disk.id] = selectedModelID
                    draft.manuallyEditedModelDiskIDs.insert(disk.id)
                    controller.rememberConfirmedTDMModel(selectedModelID, for: disk)
                }
            }
            .controlSize(.small)
        }
    }

    // MARK: - 2. Safety, Verification, Handoff & QC Metadata

    private var restoreOptionsAndQCSection: some View {
        GroupBox("2. Restore Options & QC Notes") {
            VStack(alignment: .leading, spacing: 10) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 270), alignment: .leading)], spacing: 8) {
                    Toggle("Complete Security Erase (No Password)", isOn: Binding(
                        get: { draft.forceCompleteSecurityErase },
                        set: { draft.forceCompleteSecurityErase = $0 }
                    ))
                        .help("Destroys FileVault-locked APFS containers and wipes partition tables before restoring. Always enabled automatically for locked disks.")
                    Toggle("Verify Checksum After Restore (Strict QA)", isOn: Binding(
                        get: { draft.verifyChecksumAfterRestore },
                        set: { draft.verifyChecksumAfterRestore = $0 }
                    ))
                        .help("Runs full ASR block verification on checksummed UDZO/ULFO images. Legacy UDRW images automatically switch to --noverify.")
                    Toggle("Auto-Eject Target Disk When Finished", isOn: Binding(
                        get: { draft.autoEjectWhenFinished },
                        set: { draft.autoEjectWhenFinished = $0 }
                    ))
                    Toggle("Rename Restored Volume to \"Macintosh HD\"", isOn: Binding(
                        get: { draft.renameToMacintoshHD },
                        set: { draft.renameToMacintoshHD = $0 }
                    ))
                }
                .font(.subheadline)

                HStack(spacing: 10) {
                    Text("QC Notes:")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    TextField("e.g. Battery replaced, screen clean, Grade A", text: Binding(
                        get: { draft.notesInput },
                        set: { draft.notesInput = $0 }
                    ))
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                }
            }
            .padding(4)
        }
    }

    // MARK: - 3. Compact 3-Column Pre-Restore Diff Summary Table

    private var preRestoreDiffSummaryTable: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Label("3. Pre-Restore Batch Verification (\(selectedDisks.count) Mac\(selectedDisks.count == 1 ? "" : "s"))", systemImage: "checklist")
                        .font(.subheadline.bold())
                    Spacer()
                    StatusPill(
                        text: allSelectedDisksReady ? "Batch Verified Ready" : "Action Needed",
                        icon: allSelectedDisksReady ? "checkmark.seal.fill" : "exclamationmark.triangle.fill",
                        tint: allSelectedDisksReady ? .green : .orange
                    )
                }

                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                    GridRow {
                        Text("Port / Disk")
                            .font(.caption2.bold())
                            .foregroundStyle(.secondary)
                        Text("Model + Serial")
                            .font(.caption2.bold())
                            .foregroundStyle(.secondary)
                        Text("Image + Erase Mode")
                            .font(.caption2.bold())
                            .foregroundStyle(.secondary)
                    }
                    Divider()

                    ForEach(selectedDisks) { disk in
                        let slotText = slotNumber(for: disk).map { "Slot \($0) • " } ?? ""
                        let model = assignedModel(for: disk)
                        let aNum = model.flatMap { IntelTDMModelDetector.aNumber(forModelIdentifier: $0.modelIdentifier) }
                        let serial = assignedSerial(for: disk)
                        let img = resolvedImage(for: disk)
                        let compat = incompatibilityStatus(for: disk)
                        let needsConfirm = needsAmbiguousOSConfirmation(for: disk)
                        let isSecErase = draft.forceCompleteSecurityErase || disk.isFileVaultLocked

                        GridRow(alignment: .top) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(slotText)\(disk.deviceIdentifier)")
                                    .font(.caption.monospaced().bold())
                                Text("\(disk.formattedSize) • \(disk.usbLinkSpeed?.label ?? disk.busProtocol)")
                                    .font(.caption2)
                                    .foregroundStyle(disk.usbLinkSpeed?.isSlowUSB2 == true ? .orange : .secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 4) {
                                    Text(model?.modelIdentifier ?? "Unconfirmed")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(needsConfirm ? .orange : .primary)
                                    if let aNum {
                                        Text("(\(aNum))")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                if let serial, !serial.isEmpty {
                                    Text("SN: \(serial)")
                                        .font(.caption2.monospaced().weight(.medium))
                                        .foregroundStyle(.teal)
                                } else {
                                    Text("No serial paired")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            VStack(alignment: .leading, spacing: 2) {
                                if compat.isIncompatible {
                                    Text("⊘ Incompatible DMG")
                                        .font(.caption.bold())
                                        .foregroundStyle(.red)
                                } else if needsConfirm {
                                    Text("Confirm Model First")
                                        .font(.caption.bold())
                                        .foregroundStyle(.orange)
                                } else if let img {
                                    Text(img.fileName)
                                        .font(.caption.weight(.medium))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                } else {
                                    Text("Missing Compatible DMG")
                                        .font(.caption.bold())
                                        .foregroundStyle(.orange)
                                }
                                HStack(spacing: 5) {
                                    Text(isSecErase ? "Security Erase" : "Clean Erase")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(isSecErase ? .red : .secondary)
                                    if draft.autoEjectWhenFinished {
                                        Text("• Auto-Eject")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    if draft.verifyChecksumAfterRestore {
                                        Text("• Verify")
                                            .font(.caption2)
                                            .foregroundStyle(.blue)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            .padding(4)
        }
    }

    // MARK: - High-Visibility SAFE TO UNPLUG Completion Card + Hardware QC Snapshot

    private func tdmSafeToUnplugCard(for job: ParallelJobState) -> some View {
        let autoEjected = controller.didJobRequestAutoEject(job)
        let elapsed = job.asActiveJobState().formattedElapsed()
        let qcSummary = job.hardwareQCSnapshot?.compactSummary ?? ""

        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                tdmSafeToUnplugDetails(job: job, autoEjected: autoEjected, elapsed: elapsed, qcSummary: qcSummary)
                Spacer(minLength: 8)
                tdmSafeToUnplugActions(job: job, qcSummary: qcSummary)
            }
            VStack(alignment: .leading, spacing: 10) {
                tdmSafeToUnplugDetails(job: job, autoEjected: autoEjected, elapsed: elapsed, qcSummary: qcSummary)
                HStack(spacing: 8) {
                    tdmSafeToUnplugActions(job: job, qcSummary: qcSummary)
                    Spacer()
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.green.opacity(0.14))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous)
                .stroke(Color.green.opacity(0.65), lineWidth: 1.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous))
    }

    private func tdmSafeToUnplugDetails(job: ParallelJobState, autoEjected: Bool, elapsed: String, qcSummary: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 30, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(Color.green)
                .clipShape(RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("SAFE TO UNPLUG")
                        .font(.headline.bold())
                        .foregroundStyle(.green)
                    if job.isDryRun {
                        StatusPill(text: "DRY-RUN", tint: .orange)
                    }
                    if autoEjected {
                        StatusPill(text: "Auto-Ejected", icon: "eject.fill", tint: .green)
                    }
                    if let portLabel = resolvedPortLabel(for: job), !portLabel.isEmpty {
                        StatusPill(text: portLabel, icon: "cable.connector.horizontal", tint: .blue)
                    }
                    if let sn = job.targetSerial, !sn.isEmpty {
                        StatusPill(text: "SN: \(sn)", icon: "barcode", tint: .teal)
                    }
                    StatusPill(text: elapsed, icon: "clock", tint: .secondary)
                }

                Text(job.targetModelLabel ?? job.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)

                if !qcSummary.isEmpty {
                    Text("Hardware QC: \(qcSummary)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                } else if let res = job.lastResultMessage, !res.isEmpty {
                    Text(res)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
    }

    @ViewBuilder
    private func tdmSafeToUnplugActions(job: ParallelJobState, qcSummary: String) -> some View {
        Button {
            printTDMQCLabel(for: job)
        } label: {
            Label("Print QC QR Sticker", systemImage: "qrcode")
        }
        .buttonStyle(BenchPrimaryButtonStyle(tint: .green, compact: true))

        Button {
            copyTDMQCSummary(for: job, qcSummary: qcSummary)
        } label: {
            Label("Copy QC", systemImage: "doc.on.doc")
        }
        .buttonStyle(BenchSecondaryButtonStyle(tint: .teal, compact: true))
        .help("Copy restore & Hardware QC summary to clipboard")

        Button {
            controller.dismissedSafeToUnplugJobIDs.insert(job.id)
        } label: {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Dismiss Safe to Unplug card for \(job.targetModelLabel ?? job.title)")
        .help("Dismiss card")
    }

    private func resolvedPortLabel(for job: ParallelJobState) -> String? {
        if let explicit = job.portLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return explicit
        }
        if let diskID = job.targetDiskID, let byDisk = controller.displayPortLabel(forDiskOrECID: diskID), !byDisk.isEmpty {
            return byDisk
        }
        if let sn = job.targetSerial, !sn.isEmpty, let bySN = controller.displayPortLabel(forDiskOrECID: sn), !bySN.isEmpty {
            return bySN
        }
        return nil
    }

    private func printTDMQCLabel(for job: ParallelJobState) {
        let preferredPrinter = controller.completionWebhookConfig.preferredThermalPrinterName
        let completedDate = job.completedAt ?? Date()
        let isoFormatter = ISO8601DateFormatter()

        // Avoid QR reprint race: only reuse a loaded CSV audit entry if it matches this exact job's serial
        // AND was recorded near this job's completion time; otherwise synthesize directly from ParallelJobState + HardwareQCSnapshot.
        if let serial = job.targetSerial?.trimmingCharacters(in: .whitespacesAndNewlines), !serial.isEmpty,
           let matched = controller.auditEntries.first(where: { entry in
               guard entry.serial.caseInsensitiveCompare(serial) == .orderedSame else { return false }
               if let entryDate = isoFormatter.date(from: entry.timestamp) {
                   return abs(entryDate.timeIntervalSince(completedDate)) <= 120
               }
               return false
           }) {
            _ = QCLabelGenerator.printThermalLabel(
                for: matched,
                preferredPrinterName: preferredPrinter,
                silent: false
            )
            return
        }

        let durationSec = max(1, Int(completedDate.timeIntervalSince(job.startedAt)))
        let opUser = job.ownerUsername.isEmpty
            ? (controller.auth.currentUsername.isEmpty ? "tech" : controller.auth.currentUsername)
            : job.ownerUsername
        let qc = job.hardwareQCSnapshot
        let modelID = job.targetModelLabel ?? job.title
        let marketingName = controller.intelModels.first(where: { $0.modelIdentifier == modelID })?.marketingName ?? modelID
        let portTag = resolvedPortLabel(for: job).map { "Port=\($0)" }
        let noteParts = [qc?.compactSummary, portTag, "Operator=\(opUser)"]
            .compactMap { $0 }
            .filter { !$0.isEmpty }

        let entry = AuditLogEntry(
            id: job.id,
            timestamp: isoFormatter.string(from: completedDate),
            mode: "TDM_RESTORE",
            serial: job.targetSerial ?? "",
            modelID: modelID,
            modelName: marketingName,
            cpu: "Intel",
            ramGB: "",
            ssd: qc?.ssdMediaName ?? "Internal SSD",
            smart: qc?.smartStatus ?? "Verified",
            batteryCycles: qc?.batteryCycleCount.map { "\($0)" } ?? "",
            image: job.title,
            osLabel: job.lastResultMessage ?? "macOS Restored",
            durationSeconds: durationSec,
            status: "SUCCESS",
            notes: noteParts.joined(separator: " | ")
        )
        _ = QCLabelGenerator.printThermalLabel(
            for: entry,
            preferredPrinterName: preferredPrinter,
            silent: false
        )
    }

    private func copyTDMQCSummary(for job: ParallelJobState, qcSummary: String) {
        var parts = ["SAFE TO UNPLUG — \(job.targetModelLabel ?? job.title)"]
        if let port = resolvedPortLabel(for: job), !port.isEmpty { parts.append("Port: \(port)") }
        if let sn = job.targetSerial, !sn.isEmpty { parts.append("Serial: \(sn)") }
        if !qcSummary.isEmpty { parts.append("QC: \(qcSummary)") }
        parts.append("Elapsed: \(job.asActiveJobState().formattedElapsed())")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(parts.joined(separator: " | "), forType: .string)
        controller.statusBanner = "Copied QC summary for \(job.targetModelLabel ?? job.title) to clipboard."
    }

    // MARK: - Kernel Panic Log Scanner & Eraser (Admin-only by default, grantable per user)

    private var tdmPanicLogEraserSection: some View {
        let idleCandidates = controller.tdmCandidateDisks.filter { !controller.runningTargetDiskIDs.contains($0.id) }
        let targetDisks = selectedDisks.isEmpty ? idleCandidates : selectedDisks
        let unlockedTargets = targetDisks.filter { !$0.isFileVaultLocked }
        let totalFound = targetDisks.reduce(0) { partial, disk in
            partial + (controller.tdmPanicScans[disk.id]?.totalCount ?? 0)
        }
        let hasAnyScan = targetDisks.contains { controller.tdmPanicScans[$0.id] != nil }

        return GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Label("Kernel Panic Log Scanner & Eraser (TDM)", systemImage: "waveform.path.ecg")
                        .font(.subheadline.bold())
                    StatusPill(text: "Admin / Permitted Tool", tint: .orange)
                    if hasAnyScan {
                        StatusPill(
                            text: totalFound == 0 ? "0 Panics (Clean)" : "\(totalFound) Panic Artifact(s)",
                            icon: totalFound == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                            tint: totalFound == 0 ? .green : .orange
                        )
                    }
                    Spacer()
                    if controller.auth.canErasePanicLogs {
                        Button {
                            controller.openPanicLogEraser()
                        } label: {
                            Label("Open Panic Log Eraser Popup", systemImage: "macwindow.badge.plus")
                        }
                        .buttonStyle(BenchPrimaryButtonStyle(tint: .orange, compact: true))
                        .help("Open the dedicated Panic Log Eraser popup window for Intel TDM and Apple Silicon drives.")
                    }
                }

                Text("Scans and erases /Library/Logs/DiagnosticReports (*panic*, ResetCounter, bridge-*), Retired/, T2 ProxiedDevice-Bridge/, PanicReporter staging, and DumpPanic breadcrumbs on unlocked Target Disk Mode drives without touching macOS or user data.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                if !targetDisks.isEmpty {
                    FlowLayout(spacing: 8, lineSpacing: 6) {
                        ForEach(targetDisks) { disk in
                            let scan = controller.tdmPanicScans[disk.id]
                            HStack(spacing: 6) {
                                Text(disk.deviceIdentifier)
                                    .font(.caption.monospaced().bold())
                                if disk.isFileVaultLocked || scan?.fileVaultLocked == true {
                                    StatusPill(text: "FileVault Locked", tint: .secondary)
                                } else if let scan {
                                    if let err = scan.errorMessage {
                                        StatusPill(text: "Error", tint: .red)
                                            .help(err)
                                    } else if scan.totalCount == 0 {
                                        StatusPill(text: "0 Panics", icon: "checkmark.circle.fill", tint: .green)
                                    } else {
                                        let detail = scan.bridgeCount > 0 ? " (\(scan.bridgeCount) T2)" : ""
                                        StatusPill(text: "\(scan.totalCount) Panic\(scan.totalCount == 1 ? "" : "s")\(detail)", icon: "exclamationmark.triangle.fill", tint: .orange)
                                            .help(scan.files.prefix(8).joined(separator: "\n"))
                                    }
                                } else {
                                    StatusPill(text: "Not Scanned", tint: .secondary)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.primary.opacity(0.04))
                            .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
                        }
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        Task { await controller.scanTDMPanicLogs(for: targetDisks) }
                    } label: {
                        Label(
                            controller.isScanningTDMPanics ? "Scanning…" : "Scan Panic Logs",
                            systemImage: "magnifyingglass"
                        )
                    }
                    .buttonStyle(BenchSecondaryButtonStyle(tint: .indigo, compact: true))
                    .disabled(targetDisks.isEmpty || controller.isScanningTDMPanics || controller.isErasingTDMPanics)

                    Toggle("Also clear Unified Logs", isOn: $clearUnifiedLogsOnPanicErase)
                        .toggleStyle(.checkbox)
                        .font(.caption)

                    Spacer()

                    Button {
                        activeAlert = .erasePanics(
                            targetDiskIDs: unlockedTargets.map(\.id),
                            clearUnifiedLogs: clearUnifiedLogsOnPanicErase
                        )
                    } label: {
                        Label(
                            controller.isErasingTDMPanics ? "Erasing Panics…" : "Erase Panic Logs",
                            systemImage: "trash.slash.fill"
                        )
                    }
                    .buttonStyle(BenchPrimaryButtonStyle(tint: .red, compact: true))
                    .disabled(unlockedTargets.isEmpty || controller.isScanningTDMPanics || controller.isErasingTDMPanics)
                }
            }
            .padding(4)
        }
    }

    // MARK: - Action Row

    private var actionRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                actionRowStatusLabel
                Spacer(minLength: 6)
                actionRowButtons(compact: false)
            }
            VStack(alignment: .leading, spacing: 6) {
                actionRowStatusLabel
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    actionRowButtons(compact: true)
                }
            }
        }
    }

    @ViewBuilder
    private var actionRowStatusLabel: some View {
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
    }

    @ViewBuilder
    private func actionRowButtons(compact: Bool) -> some View {
        let canRunRestore = controller.auth.hasPermission(.runRestore)
        let canClearData = controller.auth.hasPermission(.clearDataSysprep)

        if canRunRestore {
            Button {
                activeAlert = .repairBoot(targetDiskIDs: selectedDisks.map(\.id))
            } label: {
                let count = selectedDisks.count
                let repairLabel = controller.dryRunMode
                    ? (count > 1 ? "Sim Boot Repair (\(count))" : "Sim Boot Repair")
                    : (count > 1 ? "Repair Boot (\(count))" : "Repair Boot (5s)")
                Label(repairLabel, systemImage: "wrench.and.screwdriver.fill")
            }
            .buttonStyle(BenchSecondaryButtonStyle(tint: .teal, compact: compact))
            .disabled(selectedDisks.isEmpty)
            .help("Fixes flashing '?' folder & missing Option (⌥) Boot Picker drive on 2013–2017 Intel Macs in ~5 seconds without erasing macOS.")
        }

        if canClearData {
            Button {
                showingAddUserSheet = true
            } label: {
                let count = selectedDisks.count
                let addUserLabel = controller.dryRunMode
                    ? (count > 1 ? "Sim Add User (\(count))" : "Sim Add User")
                    : (count > 1 ? "Add User (\(count))" : "Add User")
                Label(addUserLabel, systemImage: "person.badge.plus")
            }
            .buttonStyle(BenchSecondaryButtonStyle(tint: .indigo, compact: compact))
            .disabled(selectedDisks.isEmpty || hasLockedDiskSelected)
            .help(hasLockedDiskSelected
                  ? "Add User requires an unlocked macOS volume and never erases drives. Unlock the drive first or use Erase & Restore."
                  : "Adds a local Administrator account (default: admin / hello) to the selected drive without erasing macOS or any files.")

            Button {
                activeAlert = .sysprep(targetDiskIDs: selectedDisks.map(\.id))
            } label: {
                let count = selectedDisks.count
                let sysprepLabel = controller.dryRunMode
                    ? (count > 1 ? "Sim Clean Data (\(count))" : "Sim Clean Data")
                    : (count > 1 ? "Clean User Data (\(count) → Hello)" : "Clean User Data (Sysprep → Hello)")
                Label(sysprepLabel, systemImage: "sparkles")
            }
            .buttonStyle(BenchPrimaryButtonStyle(tint: .purple, compact: compact))
            .disabled(selectedDisks.isEmpty || hasLockedDiskSelected)
            .help(hasLockedDiskSelected
                  ? "Clean User Data (Sysprep) requires an unlocked macOS volume. For FileVault-locked SSDs, use Complete Security Erase & Restore."
                  : "Deletes existing user accounts & home data and resets Setup Assistant to the 'Hello' screen without erasing macOS.")
        }

        Button {
            activeAlert = .eraseRestore(targetDiskIDs: selectedDisks.map(\.id))
        } label: {
            let count = selectedDisks.count
            let labelText: String = {
                if controller.dryRunMode {
                    return count > 1 ? "Simulate Restore (\(count))" : "Simulate Restore"
                }
                if hasLockedDiskSelected || draft.forceCompleteSecurityErase {
                    return count > 1 ? "Security Erase & Restore (\(count))" : "Security Erase & Restore"
                }
                return count > 1 ? "Erase & Restore (\(count) Parallel)" : "Erase & Restore"
            }()
            Label(labelText, systemImage: "bolt.fill")
        }
        .buttonStyle(BenchPrimaryButtonStyle(tint: controller.dryRunMode ? .orange : .red, compact: compact))
        .disabled(!canRunRestore || !allSelectedDisksReady)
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
            let portTag = resolvedPortLabel(for: job).map { " [\($0)]" } ?? ""
            return OperationHeroItem(
                id: job.id.uuidString,
                title: "\(job.title)\(portTag)",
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
                        activeAlert = .cancelJob(
                            jobID: job.id,
                            title: job.title,
                            progressPercent: Int(job.progress * 100)
                        )
                    }
                } : nil,
                onSelect: { controller.selectJob(job.id) },
                hardwareQCSnapshot: job.hardwareQCSnapshot,
                onPrintQRSticker: (!job.isRunning && !job.didFail && !job.isDryRun) ? {
                    printTDMQCLabel(for: job)
                } : nil
            )
        }

        return LiveOperationProgressHeroSection(
            runningTitle: "Live Restore Progress — Real-Time Status",
            completedTitle: "Latest Restore Result",
            accentColor: .blue,
            items: items,
            onViewConsole: controller.auth.hasPermission(.liveConsole) ? {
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
