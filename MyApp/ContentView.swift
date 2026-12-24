//
//  ContentView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import CoreGraphics
import SwiftUI

struct ContentView: View {
    @Bindable var controller: AppController
    @State private var showLogoutConfirmWithActiveOps: Bool = false
    @State private var showChangeOwnPasswordSheet: Bool = false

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
            controller.enforceRoleNavigation()
            if controller.auth.isAdmin,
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

    private var authenticatedWorkbench: some View {
        NavigationSplitView {
            List(selection: $controller.selectedSection) {
                Section("Restore & Deploy") {
                    sidebarRow(.dashboard)
                    sidebarRow(.tdmRestore)
                    sidebarRow(.intelT2DFU)
                    sidebarRow(.appleSilicon)
                    if !controller.auth.isAdmin {
                        sidebarRow(.restoreImages)
                    }
                }

                if controller.auth.isAdmin {
                    Section("Library & Bench Tools") {
                        sidebarRow(.backupAndImages)
                        sidebarRow(.modelRules)
                        sidebarRow(.auditHistory)
                    }

                    Section("System") {
                        sidebarRow(.userManagement)
                        sidebarRow(.permissions)
                        sidebarRow(.updates)
                        sidebarRow(.settings)
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 215, ideal: 238, max: 270)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    if controller.hasAnyActiveOperation {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.mini)
                            Text("\(max(1, controller.totalRunningOperationsCount)) Active Operation\(controller.totalRunningOperationsCount == 1 ? "" : "s")")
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
                    }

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
                                    showChangeOwnPasswordSheet = true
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
                                    if controller.hasAnyActiveOperation {
                                        showLogoutConfirmWithActiveOps = true
                                    } else {
                                        controller.logoutCurrentUser()
                                    }
                                } label: {
                                    Label("Log Out", systemImage: "rectangle.portrait.and.arrow.right")
                                        .font(.caption2.weight(.semibold))
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)
                                .tint(.secondary)
                                .controlSize(.small)
                                .help("Log out / Switch user")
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
                    TargetDiskRestoreView(controller: controller)
                case .intelT2DFU:
                    IntelT2DFURestoreView(controller: controller)
                case .appleSilicon:
                    AppleSiliconRestoreView(controller: controller)
                case .restoreImages:
                    RestoreImagesLibraryView(controller: controller)
                case .backupAndImages:
                    if controller.auth.isAdmin {
                        BackupAndImagesView(controller: controller)
                    } else {
                        DashboardView(controller: controller)
                    }
                case .modelRules:
                    if controller.auth.isAdmin {
                        ModelRulesView(controller: controller)
                    } else {
                        DashboardView(controller: controller)
                    }
                case .auditHistory:
                    if controller.auth.isAdmin {
                        AuditHistoryView(controller: controller)
                    } else {
                        DashboardView(controller: controller)
                    }
                case .userManagement:
                    if controller.auth.isAdmin {
                        UserManagementView(controller: controller)
                    } else {
                        DashboardView(controller: controller)
                    }
                case .permissions:
                    if controller.auth.isAdmin {
                        PermissionsView(controller: controller)
                    } else {
                        DashboardView(controller: controller)
                    }
                case .updates:
                    if controller.auth.isAdmin {
                        AppUpdaterView(controller: controller)
                    } else {
                        DashboardView(controller: controller)
                    }
                case .settings:
                    if controller.auth.isAdmin {
                        SettingsAndCLIView(controller: controller)
                    } else {
                        DashboardView(controller: controller)
                    }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    if controller.hasAnyActiveOperation || !controller.completedReadyToUnplug.isEmpty {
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
        .sheet(isPresented: Binding(get: { controller.internetRecoveryRescue.isSheetPresented }, set: { controller.internetRecoveryRescue.isSheetPresented = $0 })) {
            InternetRecoveryRescueSheet()
                .environment(controller)
        }
        .sheet(isPresented: $showChangeOwnPasswordSheet) {
            ChangeOwnPasswordSheet(controller: controller) {
                controller.statusBanner = "Your password has been updated."
            }
        }
        .sheet(isPresented: $controller.isBarcodeScannerPresented) {
            BarcodeSerialScannerSheet(controller: controller)
        }
        .alert("Log Out While Operations Are Running?", isPresented: $showLogoutConfirmWithActiveOps) {
            Button("Stay Signed In", role: .cancel) {}
            Button("Log Out (Keep Running)") {
                controller.logoutCurrentUser()
            }
        } message: {
            Text("\(max(1, controller.totalRunningOperationsCount)) active operation(s) will continue running safely in the background while the app returns to the sign-in screen.")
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
        switch section {
        case .tdmRestore:
            return controller.runningJobs.contains { $0.category == .tdmRestore }
        case .intelT2DFU:
            return !controller.intelT2DFU.runningJobs.isEmpty || controller.intelT2DFU.isDownloadingFirmware
        case .appleSilicon:
            return !controller.appleSilicon.runningJobs.isEmpty || controller.appleSilicon.isDownloadingIPSW || controller.appleSilicon.isRunningOOBE
        case .restoreImages:
            return controller.intelT2DFU.isDownloadingFirmware || controller.appleSilicon.isDownloadingIPSW
        case .backupAndImages:
            return controller.runningJobs.contains { $0.category == .backup || $0.category == .download || $0.category == .maintenance }
        case .dashboard:
            return controller.isSyncingImages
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
/// (e.g. `SC02...` -> `C02...`) and routes the serial into Target Disk Restore or Audit History.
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
                if controller.auth.isAdmin {
                    Button {
                        let sn = controller.applyScannedSerial(rawInput)
                        if !sn.isEmpty {
                            controller.selectedSection = .auditHistory
                            dismiss()
                        }
                    } label: {
                        Label("Search Audit History", systemImage: "magnifyingglass")
                    }
                    .disabled(normalizedSerial.isEmpty)
                }

                Spacer()

                Button("Cancel") { dismiss() }
                Button("Apply Serial") {
                    submitScan()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(normalizedSerial.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 470)
        .onAppear {
            isInputFocused = true
        }
    }

    private func submitScan() {
        let sn = controller.applyScannedSerial(rawInput)
        guard !sn.isEmpty else { return }
        if controller.selectedSection != .auditHistory && controller.selectedSection != .tdmRestore {
            controller.selectedSection = .tdmRestore
        }
        dismiss()
    }
}

#Preview {
    ContentView(controller: AppController())
}
