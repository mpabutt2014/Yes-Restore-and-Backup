//
//  ContentView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import CoreGraphics
import SwiftUI

private enum ActiveRootSheet: String, Identifiable {
    case barcodeScanner
    case internetRecoveryRescue
    case panicLogEraser
    case changeOwnPassword

    var id: String { rawValue }
}

struct ContentView: View {
    @Bindable var controller: AppController
    @State private var activeRootSheet: ActiveRootSheet? = nil
    @State private var isRunnerUpgradeAvailable: Bool = false
    @State private var isZeroPromptMisconfigured: Bool = false

    private static let lowFreeSpaceThresholdBytes: Int64 = 25_000_000_000 // 25 GB

    private var runnerDiagnosticsTaskKey: String {
        "\(controller.auth.isAuthenticated)-\(controller.auth.canManagePermissionsAndUpdates)-\(controller.isZeroPromptAccessActive)-\(controller.managedPermissions.count)-\(controller.permissionStatusMessage ?? "")"
    }

    var body: some View {
        Group {
            if !controller.auth.isAuthenticated {
                LoginGateView(controller: controller)
            } else {
                authenticatedWorkbench
            }
        }
        .task {
            if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
                await controller.refreshAll()
            }
        }
        .task(id: runnerDiagnosticsTaskKey) {
            guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
            guard controller.auth.isAuthenticated && controller.auth.canManagePermissionsAndUpdates else {
                isRunnerUpgradeAvailable = false
                isZeroPromptMisconfigured = false
                return
            }
            let (upgradeAvailable, zpStatus) = await Task.detached(priority: .utility) {
                (ZeroPromptAuthService.isRunnerUpgradeAvailable(), ZeroPromptAuthService.evaluateStatus())
            }.value
            isRunnerUpgradeAvailable = upgradeAvailable
            if case .misconfigured = zpStatus {
                isZeroPromptMisconfigured = true
            } else {
                isZeroPromptMisconfigured = false
            }
        }
        .task(id: controller.auth.inactivityLockMinutes) {
            guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
            let minutes = controller.auth.inactivityLockMinutes
            guard minutes > 0 else { return }
            let thresholdSeconds = Double(minutes * 60)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled else { break }
                if controller.auth.isAuthenticated {
                    let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .null)
                    if idle >= thresholdSeconds {
                        controller.logoutCurrentUser()
                    }
                }
            }
        }
        .onChange(of: controller.auth.currentUser?.id) { _, _ in
            activeRootSheet = nil
            controller.enforceRoleNavigation()
            if controller.auth.canManagePermissionsAndUpdates,
               ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
                Task { await controller.checkForUpdatesIfScheduled() }
            }
        }
        .onChange(of: controller.selectedSection) { _, newSection in
            if controller.auth.isAuthenticated && !controller.auth.canAccess(newSection) {
                controller.selectedSection = .dashboard
            }
        }
    }

    private var hasLibraryAndBenchSections: Bool {
        controller.auth.canAccess(.backupAndImages)
            || controller.auth.canAccess(.modelRules)
            || controller.auth.canAccess(.auditHistory)
    }

    private var hasSystemSections: Bool {
        controller.auth.canAccess(.userManagement)
            || controller.auth.canAccess(.permissions)
            || controller.auth.canAccess(.updates)
            || controller.auth.canAccess(.settings)
    }

    private var authenticatedWorkbench: some View {
        NavigationSplitView {
            List(selection: $controller.selectedSection) {
                Section("Restore & Deploy") {
                    sidebarRow(.dashboard)
                    if controller.auth.canAccess(.tdmRestore) {
                        sidebarRow(.tdmRestore)
                    }
                    if controller.auth.canAccess(.intelT2DFU) {
                        sidebarRow(.intelT2DFU)
                    }
                    if controller.auth.canAccess(.appleSilicon) {
                        sidebarRow(.appleSilicon)
                    }
                    if !controller.auth.canAccess(.backupAndImages) && controller.auth.canAccess(.restoreImages) {
                        sidebarRow(.restoreImages)
                    }
                }

                if hasLibraryAndBenchSections {
                    Section("Library & Bench Tools") {
                        if controller.auth.canAccess(.backupAndImages) {
                            sidebarRow(.backupAndImages)
                        }
                        if controller.auth.canAccess(.modelRules) {
                            sidebarRow(.modelRules)
                        }
                        if controller.auth.canAccess(.auditHistory) {
                            sidebarRow(.auditHistory)
                        }
                    }
                }

                if hasSystemSections {
                    Section("System") {
                        if controller.auth.canAccess(.userManagement) {
                            sidebarRow(.userManagement)
                        }
                        if controller.auth.canAccess(.permissions) {
                            sidebarRow(.permissions)
                        }
                        if controller.auth.canAccess(.updates) {
                            sidebarRow(.updates)
                        }
                        if controller.auth.canAccess(.settings) {
                            sidebarRow(.settings)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 215, ideal: 238, max: 270)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    let visibleOpsCount = controller.visibleRunningOperationsCount()
                    if visibleOpsCount > 0 {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.mini)
                            Text("\(visibleOpsCount) Active Operation\(visibleOpsCount == 1 ? "" : "s")")
                                .font(.caption2.bold())
                                .foregroundStyle(.orange)
                            Spacer(minLength: 2)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous)
                                .fill(Color.orange.opacity(0.12))
                        )
                        .accessibilityLabel("\(visibleOpsCount) active operations running")
                    }

                    if controller.auth.canErasePanicLogs {
                        Button {
                            controller.openPanicLogEraser()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "waveform.path.ecg")
                                    .font(.caption.weight(.semibold))
                                Text("Panic Eraser")
                                    .font(.caption.weight(.semibold))
                                Spacer(minLength: 2)
                                if controller.isScanningTDMPanics || controller.isErasingTDMPanics {
                                    ProgressView()
                                        .controlSize(.mini)
                                } else {
                                    Text("⇧⌘P")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .tint(.orange)
                        .controlSize(.small)
                        .help("Open Panic Log Eraser popup from any tab without interrupting active jobs (⇧⌘P)")
                        .accessibilityLabel("Open Panic Log Eraser")
                    }

                    sidebarBenchHealthStrip

                    if let user = controller.auth.currentUser {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Image(systemName: user.role.systemImage)
                                    .font(.callout)
                                    .foregroundStyle(user.role == .admin ? .indigo : .teal)
                                    .frame(width: 22)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(user.effectiveDisplayName)
                                        .font(.caption.bold())
                                        .lineLimit(1)
                                    HStack(spacing: 4) {
                                        Text("@\(user.username)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                        Text("• \(user.role.shortBadge)")
                                            .font(.caption2.bold())
                                            .foregroundStyle(user.role == .admin ? .indigo : .teal)
                                    }
                                }
                                Spacer(minLength: 2)
                            }
                            HStack(spacing: 6) {
                                Button {
                                    controller.isBarcodeScannerPresented = false
                                    controller.isPanicLogEraserPresented = false
                                    controller.internetRecoveryRescue.isSheetPresented = false
                                    activeRootSheet = .changeOwnPassword
                                } label: {
                                    Label("Password", systemImage: "key.fill")
                                        .font(.caption2.weight(.semibold))
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .help("Change my password")
                                .accessibilityLabel("Change my password")

                                Button {
                                    controller.requestSignOut()
                                } label: {
                                    Label("Log Out", systemImage: "rectangle.portrait.and.arrow.right")
                                        .font(.caption2.weight(.semibold))
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)
                                .tint(.secondary)
                                .controlSize(.small)
                                .help("Log out / Switch user (⌘⇧L)")
                                .accessibilityLabel("Log out")
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous)
                                .fill(Color.primary.opacity(0.05))
                        )
                    }

                    Divider()

                    HStack(spacing: 8) {
                        Image("AppLogo")
                            .resizable()
                            .interpolation(.high)
                            .scaledToFit()
                            .frame(width: 28, height: 28)
                            .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(AppMetadata.appName) v\(AppUpdateService.currentAppVersion)")
                                .font(.caption.bold())
                                .lineLimit(1)
                            Text(AppMetadata.author)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .padding(10)
            }
        } detail: {
            Group {
                switch controller.selectedSection {
                case .dashboard:
                    DashboardView(controller: controller)
                case .tdmRestore:
                    if controller.auth.canAccess(.tdmRestore) {
                        TargetDiskRestoreView(controller: controller)
                    } else {
                        DashboardView(controller: controller)
                    }
                case .intelT2DFU:
                    if controller.auth.canAccess(.intelT2DFU) {
                        IntelT2DFURestoreView(controller: controller)
                    } else {
                        DashboardView(controller: controller)
                    }
                case .appleSilicon:
                    if controller.auth.canAccess(.appleSilicon) {
                        AppleSiliconRestoreView(controller: controller)
                    } else {
                        DashboardView(controller: controller)
                    }
                case .restoreImages:
                    if controller.auth.canAccess(.restoreImages) {
                        RestoreImagesLibraryView(controller: controller)
                    } else {
                        DashboardView(controller: controller)
                    }
                case .backupAndImages:
                    if controller.auth.canAccess(.backupAndImages) {
                        BackupAndImagesView(controller: controller)
                    } else {
                        DashboardView(controller: controller)
                    }
                case .modelRules:
                    if controller.auth.canAccess(.modelRules) {
                        ModelRulesView(controller: controller)
                    } else {
                        DashboardView(controller: controller)
                    }
                case .auditHistory:
                    if controller.auth.canAccess(.auditHistory) {
                        AuditHistoryView(controller: controller)
                    } else {
                        DashboardView(controller: controller)
                    }
                case .userManagement:
                    if controller.auth.canAccess(.userManagement) {
                        UserManagementView(controller: controller)
                    } else {
                        DashboardView(controller: controller)
                    }
                case .permissions:
                    if controller.auth.canAccess(.permissions) {
                        PermissionsView(controller: controller)
                    } else {
                        DashboardView(controller: controller)
                    }
                case .updates:
                    if controller.auth.canAccess(.updates) {
                        AppUpdaterView(controller: controller)
                    } else {
                        DashboardView(controller: controller)
                    }
                case .settings:
                    if controller.auth.canAccess(.settings) {
                        SettingsAndCLIView(controller: controller)
                    } else {
                        DashboardView(controller: controller)
                    }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    if controller.visibleRunningOperationsCount() > 0 || !controller.completedReadyToUnplug.isEmpty {
                        ActiveOperationsStripView(controller: controller)
                    }
                    if let banner = controller.statusBanner {
                        let bannerTone = statusBannerTone(for: banner)
                        HStack(spacing: 8) {
                            Image(systemName: bannerTone.icon)
                                .foregroundStyle(bannerTone.color)
                            Text(banner)
                                .font(.callout)
                                .textSelection(.enabled)
                                .lineLimit(2)
                            Spacer()
                            Button {
                                controller.statusBanner = nil
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .help("Dismiss notification")
                            .accessibilityLabel("Dismiss notification")
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.regularMaterial)
                        .overlay(alignment: .bottom) {
                            Divider()
                        }
                    }
                }
            }
        }
        .frame(minWidth: 980, minHeight: 650)
        .sheet(item: $activeRootSheet) { sheet in
            switch sheet {
            case .barcodeScanner:
                BarcodeSerialScannerSheet(controller: controller)
            case .internetRecoveryRescue:
                InternetRecoveryRescueSheet()
                    .environment(controller)
            case .panicLogEraser:
                PanicLogEraserSheet(controller: controller)
            case .changeOwnPassword:
                ChangeOwnPasswordSheet(controller: controller) {
                    controller.statusBanner = "Your password has been updated."
                }
            }
        }
        .onAppear {
            syncActiveRootSheetFromController()
        }
        .onChange(of: controller.isBarcodeScannerPresented) { _, presented in
            if presented {
                if controller.hasBarcodeCapableSection {
                    controller.isPanicLogEraserPresented = false
                    controller.internetRecoveryRescue.isSheetPresented = false
                    activeRootSheet = .barcodeScanner
                } else {
                    controller.isBarcodeScannerPresented = false
                }
            } else if activeRootSheet == .barcodeScanner {
                activeRootSheet = nil
            }
        }
        .onChange(of: controller.isPanicLogEraserPresented) { _, presented in
            if presented {
                if controller.auth.canErasePanicLogs {
                    controller.isBarcodeScannerPresented = false
                    controller.internetRecoveryRescue.isSheetPresented = false
                    activeRootSheet = .panicLogEraser
                } else {
                    controller.isPanicLogEraserPresented = false
                }
            } else if activeRootSheet == .panicLogEraser {
                activeRootSheet = nil
            }
        }
        .onChange(of: controller.internetRecoveryRescue.isSheetPresented) { _, presented in
            if presented {
                if controller.auth.hasPermission(.internetRecoveryRescue) && controller.auth.hasPermission(.runRestore) {
                    controller.isBarcodeScannerPresented = false
                    controller.isPanicLogEraserPresented = false
                    activeRootSheet = .internetRecoveryRescue
                } else {
                    controller.internetRecoveryRescue.isSheetPresented = false
                }
            } else if activeRootSheet == .internetRecoveryRescue {
                activeRootSheet = nil
            }
        }
        .onChange(of: activeRootSheet) { oldValue, newValue in
            guard oldValue != newValue else { return }
            if oldValue == .barcodeScanner && newValue != .barcodeScanner {
                controller.isBarcodeScannerPresented = false
            }
            if oldValue == .panicLogEraser && newValue != .panicLogEraser {
                controller.isPanicLogEraserPresented = false
            }
            if oldValue == .internetRecoveryRescue && newValue != .internetRecoveryRescue {
                controller.internetRecoveryRescue.isSheetPresented = false
            }
        }
        .alert("Log Out While Operations Are Running?", isPresented: $controller.showLogoutConfirmWithActiveOps) {
            Button("Stay Signed In", role: .cancel) {}
            Button("Log Out (Keep Running)") {
                controller.logoutCurrentUser()
            }
        } message: {
            let visible = controller.visibleRunningOperationsCount()
            if visible > 0 {
                Text("\(visible) active operation(s) will continue running safely in the background while the app returns to the sign-in screen.")
            } else {
                Text("Active bench operation(s) will continue running safely in the background while the app returns to the sign-in screen.")
            }
        }
    }

    private func syncActiveRootSheetFromController() {
        if controller.isPanicLogEraserPresented {
            if controller.auth.canErasePanicLogs {
                activeRootSheet = .panicLogEraser
            } else {
                controller.isPanicLogEraserPresented = false
            }
        } else if controller.internetRecoveryRescue.isSheetPresented {
            if controller.auth.hasPermission(.internetRecoveryRescue) && controller.auth.hasPermission(.runRestore) {
                activeRootSheet = .internetRecoveryRescue
            } else {
                controller.internetRecoveryRescue.isSheetPresented = false
            }
        } else if controller.isBarcodeScannerPresented {
            if controller.hasBarcodeCapableSection {
                activeRootSheet = .barcodeScanner
            } else {
                controller.isBarcodeScannerPresented = false
            }
        }
    }

    // MARK: - Sidebar Footer Bench Health Strip

    private var sidebarBenchHealthStrip: some View {
        let driveBytes: Int64? = {
            if let b = controller.storageBreakdown, b.isMounted {
                return b.availableBytes
            }
            if controller.activeWorkspaceMode == .hostMac, let h = controller.hostWorkspaceStatus {
                return h.availableBytes
            }
            return nil
        }()
        let driveMounted = driveBytes != nil
        let driveFreeFormatted: String? = driveBytes.map {
            ByteCountFormatter.string(fromByteCount: max(0, $0), countStyle: .file)
        }
        let driveHealthy = (driveBytes ?? 0) >= Self.lowFreeSpaceThresholdBytes

        return VStack(alignment: .leading, spacing: 5) {
            if controller.auth.canManagePermissionsAndUpdates {
                adminBenchHealthContent(
                    driveBytes: driveBytes,
                    driveFreeFormatted: driveFreeFormatted,
                    driveHealthy: driveHealthy
                )
            } else {
                standardUserBenchHealthContent(
                    driveMounted: driveMounted,
                    driveFreeFormatted: driveFreeFormatted,
                    driveHealthy: driveHealthy
                )
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous)
                .stroke(Color.primary.opacity(0.07), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func standardUserBenchHealthContent(
        driveMounted: Bool,
        driveFreeFormatted: String?,
        driveHealthy: Bool
    ) -> some View {
        let activeJobs = controller.visibleRunningOperationsCount()
        let driveStatusLabel = driveMounted ? "Drive Ready" : "Drive Missing"
        let driveStatusColor: Color = driveMounted ? (driveHealthy ? .green : .orange) : .red
        let driveTooltip: String = {
            if let free = driveFreeFormatted {
                return driveHealthy
                    ? "Restore drive ready with \(free) free space. Click to view Dashboard."
                    : "Restore drive mounted with low free space (\(free)). Click to view Dashboard."
            }
            return "Restore drive is not connected. Connect the imaging drive or ask an Administrator."
        }()
        let spaceLabel = driveFreeFormatted.map { "\($0) Free" } ?? "No Space Data"
        let jobsLabel = activeJobs == 0 ? "0 Active Jobs" : "\(activeJobs) Active Job\(activeJobs == 1 ? "" : "s")"
        let totalImages = controller.images.count + controller.intelT2DFU.localIPSWs.count + controller.appleSilicon.localIPSWs.count

        HStack(spacing: 4) {
            Text("BENCH STATUS")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.secondary)
            Spacer(minLength: 2)
        }

        LazyVGrid(columns: [GridItem(.flexible(), spacing: 5), GridItem(.flexible(), spacing: 5)], spacing: 5) {
            healthChip(
                label: driveStatusLabel,
                dotColor: driveStatusColor,
                tooltip: driveTooltip,
                destination: .dashboard
            )
            healthChip(
                label: spaceLabel,
                dotColor: driveMounted ? (driveHealthy ? .green : .orange) : .secondary,
                tooltip: driveMounted
                    ? "Available free space on restore library drive: \(spaceLabel)."
                    : "Connect the restore library drive to view available free space.",
                destination: .dashboard
            )
            healthChip(
                label: jobsLabel,
                dotColor: activeJobs > 0 ? .blue : .green,
                tooltip: activeJobs > 0
                    ? "\(activeJobs) restore or rescue job(s) currently running on this bench."
                    : "No active restore jobs running.",
                destination: .dashboard
            )
            healthChip(
                label: "\(totalImages) Images",
                dotColor: totalImages > 0 ? .teal : .orange,
                tooltip: "\(controller.images.count) macOS DMG(s) and \(controller.intelT2DFU.localIPSWs.count + controller.appleSilicon.localIPSWs.count) DFU IPSW(s) ready.",
                destination: controller.auth.canAccess(.backupAndImages) ? .backupAndImages : .restoreImages
            )
        }
    }

    @ViewBuilder
    private func adminBenchHealthContent(
        driveBytes: Int64?,
        driveFreeFormatted: String?,
        driveHealthy: Bool
    ) -> some View {
        let driveLabel = driveFreeFormatted ?? "Drive Off"
        let driveTooltip: String = {
            guard let formatted = driveFreeFormatted else {
                return "Active workspace drive is not mounted (\(controller.activeDrivePath))."
            }
            return driveHealthy
                ? "Active workspace free space: \(formatted)"
                : "Low workspace free space: \(formatted) (< 25 GB recommended)"
        }()

        let zpActive = controller.isZeroPromptAccessActive
        let zpTooltip = zpActive
            ? "Zero-Prompt Root active — restores & backups run without password prompts."
            : "Zero-Prompt Root not active — password prompt required for privileged operations."

        let adminPermActionRequired = controller.managedPermissions.first(where: { $0.id == .adminAutomation })?.state == .actionRequired
        let showUpgradeRunnerPill = isRunnerUpgradeAvailable || isZeroPromptMisconfigured || adminPermActionRequired

        let fdaItem = controller.managedPermissions.first(where: { $0.id == .fullDiskAccess })
        let fdaGranted = fdaItem?.state == .granted
        let signerUpdateProof = controller.benchSigningStatus?.isFDAUpdateProof ?? false
        let fdaChecked = fdaItem != nil
        let fdaColor: Color = !fdaChecked ? .secondary : ((fdaGranted && signerUpdateProof) ? .green : .orange)
        let fdaLabel: String = !fdaChecked ? "FDA …" : (fdaGranted ? (signerUpdateProof ? "FDA+Sign" : "FDA AdHoc") : "FDA Need")
        let fdaTooltip: String = {
            if !fdaChecked { return "Checking Full Disk Access & Bench Signer…" }
            if fdaGranted && signerUpdateProof { return "Full Disk Access granted & Persistent Bench Signer active." }
            if fdaGranted { return "Full Disk Access granted, but app uses an ad-hoc signature (Bench Signer recommended)." }
            return "Full Disk Access action required for complete disk & OOBE operations."
        }()

        let cacheStatus = controller.appleSilicon.contentCacheStatus

        HStack(spacing: 4) {
            Text("BENCH HEALTH")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.secondary)
            Spacer(minLength: 2)
            Button {
                Task { await controller.refreshAll() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .disabled(controller.isRefreshingDisks)
            .help("Refresh bench health status")
            .accessibilityLabel("Refresh bench health status")
        }

        LazyVGrid(columns: [GridItem(.flexible(), spacing: 5), GridItem(.flexible(), spacing: 5)], spacing: 5) {
            healthChip(
                label: driveLabel,
                dotColor: driveHealthy ? .green : .orange,
                tooltip: driveTooltip,
                destination: .dashboard
            )
            healthChip(
                label: zpActive ? "Root: Auto" : "Root: Ask",
                dotColor: zpActive ? .green : .orange,
                tooltip: zpTooltip,
                destination: .permissions
            )
            healthChip(
                label: fdaLabel,
                dotColor: fdaColor,
                tooltip: fdaTooltip,
                destination: .permissions
            )
            if controller.auth.canControlHostContentCache, let cache = cacheStatus {
                let cacheHasError = (cache.activated && !cache.active) || (cache.registrationError != nil && !cache.registrationError!.isEmpty)
                let cacheColor: Color = cache.active ? .green : (cacheHasError ? .orange : .secondary)
                let cacheLabel = cache.active ? "Cache: ON" : (cacheHasError ? "Cache: Fix" : "Cache: Off")
                let cacheTip = cache.active
                    ? "Apple Content Cache active (\(cache.formattedCacheUsed) cached)."
                    : (cacheHasError ? "Apple Content Cache enabled with registration warning." : "Apple Content Cache is currently off.")
                healthChip(
                    label: cacheLabel,
                    dotColor: cacheColor,
                    tooltip: cacheTip,
                    destination: .appleSilicon
                )
            }
        }

        if showUpgradeRunnerPill {
            Button {
                controller.selectedSection = .permissions
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 10, weight: .bold))
                    Text("Upgrade Runner")
                        .font(.system(size: 10, weight: .bold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .opacity(0.7)
                }
                .foregroundStyle(.orange)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity)
                .background(Color.orange.opacity(0.14))
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .stroke(Color.orange.opacity(0.40), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .help("Outdated or misconfigured Zero-Prompt root runner detected. Click to open Permissions & upgrade to V3.")
            .accessibilityLabel("Upgrade Zero-Prompt Runner to V3 in Permissions")
        }
    }

    @ViewBuilder
    private func healthChip(
        label: String,
        dotColor: Color,
        tooltip: String,
        destination: AppSection
    ) -> some View {
        let canOpen = controller.auth.canAccess(destination)
        let chipBody = HStack(spacing: 4) {
            Circle()
                .fill(dotColor)
                .frame(width: 6, height: 6)
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(dotColor.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

        if canOpen {
            Button {
                controller.selectedSection = destination
            } label: {
                chipBody
            }
            .buttonStyle(.plain)
            .help(tooltip)
            .accessibilityLabel("\(label). \(tooltip)")
        } else {
            chipBody
                .help(tooltip)
                .accessibilityLabel("\(label). \(tooltip)")
        }
    }

    private func sidebarRow(_ section: AppSection) -> some View {
        Label {
            HStack(spacing: 5) {
                Text(section.rawValue)
                    .lineLimit(1)
                Spacer(minLength: 2)
                if isSectionActive(section) {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 6, height: 6)
                        .help("Active operation running in this section")
                }
                if section == .tdmRestore && !controller.tdmCandidateDisks.isEmpty {
                    badge("\(controller.tdmCandidateDisks.count)", color: .blue)
                } else if section == .intelT2DFU && !controller.intelT2DFU.devices.isEmpty {
                    badge("\(controller.intelT2DFU.devices.count)", color: .orange)
                } else if section == .appleSilicon && !controller.appleSilicon.devices.isEmpty {
                    badge("\(controller.appleSilicon.devices.count)", color: .indigo)
                } else if section == .restoreImages {
                    let readyCount = controller.images.count + controller.intelT2DFU.localIPSWs.count + controller.appleSilicon.localIPSWs.count
                    if readyCount > 0 {
                        badge("\(readyCount)", color: .teal)
                    }
                } else if section == .userManagement {
                    badge("\(controller.auth.users.count)", color: .secondary)
                } else if section == .permissions && controller.permissionsActionRequiredCount > 0 {
                    badge("\(controller.permissionsActionRequiredCount)", color: .orange)
                } else if section == .updates, let rel = controller.availableUpdateRelease {
                    badge("v\(rel.version)", color: .green)
                }
            }
        } icon: {
            Image(systemName: section.systemImage)
        }
        .tag(section)
    }

    private func isSectionActive(_ section: AppSection) -> Bool {
        let currentUser = controller.auth.currentUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        switch section {
        case .tdmRestore:
            return controller.runningJobs.contains { $0.category == .tdmRestore && controller.isJobVisibleToCurrentUser($0) }
        case .intelT2DFU:
            let hasVisibleT2Job = controller.intelT2DFU.runningJobs.contains { job in
                if controller.auth.isAdmin { return true }
                let owner = job.ownerUsername.trimmingCharacters(in: .whitespacesAndNewlines)
                return owner.isEmpty || (!currentUser.isEmpty && owner.caseInsensitiveCompare(currentUser) == .orderedSame)
            }
            return hasVisibleT2Job || (controller.intelT2DFU.isDownloadingFirmware && controller.auth.canManageBackupAndLibrary)
        case .appleSilicon:
            let hasVisibleMJob = controller.appleSilicon.runningJobs.contains { job in
                if controller.auth.isAdmin { return true }
                let owner = job.ownerUsername.trimmingCharacters(in: .whitespacesAndNewlines)
                return owner.isEmpty || (!currentUser.isEmpty && owner.caseInsensitiveCompare(currentUser) == .orderedSame)
            }
            return hasVisibleMJob
                || (controller.appleSilicon.isDownloadingIPSW && controller.auth.canManageBackupAndLibrary)
                || controller.appleSilicon.isRunningOOBE
        case .restoreImages:
            return controller.auth.canManageBackupAndLibrary
                && (controller.intelT2DFU.isDownloadingFirmware || controller.appleSilicon.isDownloadingIPSW)
        case .backupAndImages:
            return controller.runningJobs.contains {
                ($0.category == .backup || $0.category == .download || $0.category == .maintenance)
                && controller.isJobVisibleToCurrentUser($0)
            }
        case .dashboard:
            return controller.auth.canDeployAndSync && controller.isSyncingImages
        default:
            return false
        }
    }

    private func statusBannerTone(for text: String) -> (icon: String, color: Color) {
        let low = text.lowercased()
        if low.contains("failed") || low.contains("error") || low.contains("blocked") || low.contains("cannot") {
            return ("exclamationmark.triangle.fill", .orange)
        }
        if low.contains("succeeded") || low.contains("completed") || low.contains("verified") || low.contains("ready") || low.contains("copied") || low.contains("enabled") {
            return ("checkmark.circle.fill", .green)
        }
        return ("info.circle.fill", .blue)
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.bold())
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(color.opacity(0.2))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }
}

/// Fast USB barcode / QR serial scanner sheet (⌘B) that normalizes Apple box barcode prefixes
/// (e.g. `SC02...` -> `C02...`) and routes the serial cleanly via `pendingBarcodeDispatch`.
private struct BarcodeSerialScannerSheet: View {
    @Bindable var controller: AppController
    @Environment(\.dismiss) private var dismiss

    @State private var rawInput: String = ""
    @FocusState private var isInputFocused: Bool

    private var normalizedSerial: String {
        SerialBarcodeNormalizer.normalize(rawInput)
    }

    private var isPlausible: Bool {
        SerialBarcodeNormalizer.isPlausibleAppleSerial(rawInput)
    }

    private var defaultTargetSection: AppSection {
        switch controller.selectedSection {
        case .auditHistory where controller.auth.canAccess(.auditHistory):
            return .auditHistory
        case .tdmRestore where controller.auth.canAccess(.tdmRestore),
             .appleSilicon where controller.auth.canAccess(.appleSilicon),
             .intelT2DFU where controller.auth.canAccess(.intelT2DFU):
            return controller.selectedSection
        default:
            if controller.auth.canAccess(.tdmRestore) { return .tdmRestore }
            if controller.auth.canAccess(.appleSilicon) { return .appleSilicon }
            if controller.auth.canAccess(.intelT2DFU) { return .intelT2DFU }
            if controller.auth.canAccess(.auditHistory) { return .auditHistory }
            return .dashboard
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "barcode.viewfinder")
                    .font(.title2)
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Scan Mac Serial Barcode (⌘B)")
                        .font(.headline)
                    Text("Scan with any USB keyboard-wedge barcode scanner or paste a serial. Leading Apple 'S' box prefixes are stripped automatically.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            TextField("Scan barcode or type serial (e.g. SC02X1234ABCD)…", text: $rawInput)
                .textFieldStyle(.roundedBorder)
                .font(.system(.title3, design: .monospaced))
                .focused($isInputFocused)
                .accessibilityLabel("Mac serial barcode input")
                .onSubmit {
                    submitScan()
                }

            if !normalizedSerial.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: isPlausible ? "checkmark.circle.fill" : "info.circle.fill")
                        .foregroundStyle(isPlausible ? .green : .orange)
                    Text("Normalized Serial: \(normalizedSerial)")
                        .font(.callout.monospaced().bold())
                    Spacer()
                    StatusPill(
                        text: isPlausible ? "VALID FORMAT" : "\(normalizedSerial.count) CHARS",
                        color: isPlausible ? .green : .orange
                    )
                }
                .padding(10)
                .background(.quaternary.opacity(0.35))
                .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
            }

            HStack {
                if controller.auth.canAccess(.auditHistory) {
                    Button {
                        let sn = controller.applyScannedSerial(rawInput, targetSection: .auditHistory)
                        if !sn.isEmpty {
                            dismiss()
                        }
                    } label: {
                        Label("Search Audit History", systemImage: "magnifyingglass")
                    }
                    .disabled(normalizedSerial.isEmpty)
                }

                Spacer()

                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)

                Button("Apply Serial") {
                    submitScan()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(normalizedSerial.isEmpty || !controller.hasBarcodeCapableSection)
            }
        }
        .padding(20)
        .frame(width: 470)
        .onAppear {
            isInputFocused = true
        }
    }

    private func submitScan() {
        guard controller.hasBarcodeCapableSection else { return }
        let sn = controller.applyScannedSerial(rawInput, targetSection: defaultTargetSection)
        guard !sn.isEmpty else { return }
        dismiss()
    }
}

#Preview {
    ContentView(controller: AppController())
}
