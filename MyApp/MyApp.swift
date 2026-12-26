//
//  MyApp.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import AppKit
import SwiftUI

@MainActor
final class AppLifecycleDelegate: NSObject, NSApplicationDelegate {
    weak var controller: AppController?

    private func isAdminOwnedUsername(_ username: String, in controller: AppController) -> Bool {
        let trimmed = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return controller.auth.users.contains { user in
            user.role == .admin && user.username.caseInsensitiveCompare(trimmed) == .orderedSame
        }
    }

    /// Returns `true` when an Administrator-owned operation or another technician's active job
    /// is running in the background so Standard Users cannot terminate work they do not own.
    private func hasActiveRestrictedOperations(in controller: AppController) -> Bool {
        let currentUser = controller.auth.currentUsername.trimmingCharacters(in: .whitespacesAndNewlines)

        if controller.runningJobs.contains(where: { job in
            if job.ownerRole == .admin { return true }
            let owner = job.ownerUsername.trimmingCharacters(in: .whitespacesAndNewlines)
            if !owner.isEmpty && (currentUser.isEmpty || owner.caseInsensitiveCompare(currentUser) != .orderedSame) {
                return true
            }
            if job.category != .tdmRestore && !controller.auth.canManageBackupAndLibrary {
                return true
            }
            return false
        }) {
            return true
        }

        if controller.isSyncingImages
            || controller.isDeploying
            || controller.isSettingUpHost
            || controller.isVerifyingAllImages
            || controller.isCleaningStaging
            || controller.isUpdating
            || controller.appleSilicon.isUpdatingContentCache
            || controller.appleSilicon.isDownloadingIPSW
            || controller.intelT2DFU.isDownloadingFirmware {
            return true
        }

        if (controller.isScanningTDMPanics || controller.isErasingTDMPanics || controller.appleSilicon.isErasingOOBEPanics)
            && !controller.auth.canErasePanicLogs {
            return true
        }

        if controller.appleSilicon.runningJobs.contains(where: { job in
            if isAdminOwnedUsername(job.ownerUsername, in: controller) { return true }
            let owner = job.ownerUsername.trimmingCharacters(in: .whitespacesAndNewlines)
            return !owner.isEmpty && (currentUser.isEmpty || owner.caseInsensitiveCompare(currentUser) != .orderedSame)
        }) {
            return true
        }

        if controller.intelT2DFU.runningJobs.contains(where: { job in
            if isAdminOwnedUsername(job.ownerUsername, in: controller) { return true }
            let owner = job.ownerUsername.trimmingCharacters(in: .whitespacesAndNewlines)
            return !owner.isEmpty && (currentUser.isEmpty || owner.caseInsensitiveCompare(currentUser) != .orderedSame)
        }) {
            return true
        }

        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        DFUHostConflictGuard.shared.releaseAllGuards()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let controller, controller.hasAnyActiveOperation, !controller.isUpdating else {
            return .terminateNow
        }

        // Lock-screen quit protection: prevent terminating background operations while signed out.
        if !controller.auth.isAuthenticated {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Active Bench Operations Are Running"
            alert.informativeText = "Background restore, backup, or sync operations are currently running while the app is locked. Sign in as an Administrator before quitting."
            alert.addButton(withTitle: "Keep Running")
            _ = alert.runModal()
            return .terminateCancel
        }

        // Standard User quit protection: block terminating Admin or other technicians' active operations
        // without disclosing details about those background jobs.
        if !controller.auth.isAdmin && hasActiveRestrictedOperations(in: controller) {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Protected Bench Operations Are Currently Running"
            alert.informativeText = "One or more Administrator or other technician operations are currently running in the background. Standard Users cannot terminate operations they do not own.\n\nPlease wait for them to finish, ask an Administrator to sign in, or Log Out instead — background operations will continue safely."
            alert.addButton(withTitle: "Keep Running")
            alert.addButton(withTitle: "Log Out Instead")

            let response = alert.runModal()
            if response == .alertSecondButtonReturn {
                controller.logoutCurrentUser()
            }
            return .terminateCancel
        }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Active Imaging, DFU, or Rescue Operations Are Running"
        let visibleActive = max(1, controller.visibleRunningOperationsCount())
        alert.informativeText = "\(visibleActive) operation(s) are currently running (TDM, Intel T2 DFU, M-Series DFU, Rescue, Firmware Download, or Maintenance). Quitting now may leave a target Mac or image incomplete."
        alert.addButton(withTitle: "Keep Running")
        alert.addButton(withTitle: "Cancel Operations & Quit")

        let response = alert.runModal()
        if response == .alertSecondButtonReturn {
            let isAdmin = controller.auth.isAdmin
            let currentUser = controller.auth.currentUsername.trimmingCharacters(in: .whitespacesAndNewlines)
            Task { @MainActor in
                await controller.cancelAllJobs()
                if isAdmin {
                    controller.appleSilicon.cancelAllActive()
                } else {
                    for job in controller.appleSilicon.runningJobs where job.ownerUsername.isEmpty || job.ownerUsername.caseInsensitiveCompare(currentUser) == .orderedSame {
                        controller.appleSilicon.cancelJob(id: job.id)
                    }
                }
                for job in controller.intelT2DFU.runningJobs where isAdmin || job.ownerUsername.isEmpty || job.ownerUsername.caseInsensitiveCompare(currentUser) == .orderedSame {
                    controller.intelT2DFU.cancelJob(job)
                }
                if isAdmin {
                    controller.intelT2DFU.cancelFirmwareDownload()
                    controller.appleSilicon.cancelIPSWDownload()
                    if controller.isSyncingImages {
                        controller.cancelSync()
                    }
                }
                if controller.appleSilicon.isRunningOOBE {
                    controller.appleSilicon.cancelOOBEOperation()
                }
                if controller.internetRecoveryRescue.isActive {
                    controller.internetRecoveryRescue.cancelRescue(app: controller)
                }
                DFUHostConflictGuard.shared.releaseAllGuards()
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
        return .terminateCancel
    }
}

@main
struct YesRestoreBackupApp: App {
    @NSApplicationDelegateAdaptor(AppLifecycleDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    @State private var controller = AppController()

    private var menuBarActiveSummary: (count: Int, progresses: [Double]) {
        guard controller.auth.isAuthenticated else {
            return (0, [])
        }
        if controller.auth.isAdmin {
            var progresses = controller.runningJobs.map(\.progress)
                + controller.appleSilicon.runningJobs.map(\.progress)
                + controller.intelT2DFU.runningJobs.map(\.progress)
            if controller.appleSilicon.isDownloadingIPSW {
                progresses.append(controller.appleSilicon.ipswDownloadProgress)
            }
            if controller.intelT2DFU.isDownloadingFirmware {
                progresses.append(controller.intelT2DFU.firmwareDownloadProgress)
            }
            if controller.appleSilicon.isRunningOOBE {
                progresses.append(controller.appleSilicon.oobeProgress)
            }
            if controller.isSyncingImages, let syncProg = controller.syncProgress {
                progresses.append(syncProg.fraction)
            }
            let total = controller.hasAnyActiveOperation ? max(1, controller.totalRunningOperationsCount) : 0
            return (total, progresses)
        } else {
            let currentUser = controller.auth.currentUsername.trimmingCharacters(in: .whitespacesAndNewlines)
            let visibleJobs = controller.runningJobs.filter { controller.isJobVisibleToCurrentUser($0) }
            let t2Jobs = controller.auth.canAccess(.intelT2DFU)
                ? controller.intelT2DFU.runningJobs.filter {
                    let owner = $0.ownerUsername.trimmingCharacters(in: .whitespacesAndNewlines)
                    return owner.isEmpty || (!currentUser.isEmpty && owner.caseInsensitiveCompare(currentUser) == .orderedSame)
                }
                : []
            let mJobs = controller.auth.canAccess(.appleSilicon)
                ? controller.appleSilicon.runningJobs.filter {
                    let owner = $0.ownerUsername.trimmingCharacters(in: .whitespacesAndNewlines)
                    return owner.isEmpty || (!currentUser.isEmpty && owner.caseInsensitiveCompare(currentUser) == .orderedSame)
                }
                : []
            let showOOBE = controller.appleSilicon.isRunningOOBE && controller.auth.canAccess(.appleSilicon)
            let showMIPSW = controller.appleSilicon.isDownloadingIPSW && controller.auth.canAccess(.appleSilicon) && controller.auth.canManageBackupAndLibrary
            let showT2IPSW = controller.intelT2DFU.isDownloadingFirmware && controller.auth.canAccess(.intelT2DFU) && controller.auth.canManageBackupAndLibrary
            let showSync = controller.isSyncingImages && controller.auth.canDeployAndSync

            var progresses = visibleJobs.map(\.progress) + t2Jobs.map(\.progress) + mJobs.map(\.progress)
            if showOOBE { progresses.append(controller.appleSilicon.oobeProgress) }
            if showMIPSW { progresses.append(controller.appleSilicon.ipswDownloadProgress) }
            if showT2IPSW { progresses.append(controller.intelT2DFU.firmwareDownloadProgress) }
            if showSync, let syncProg = controller.syncProgress { progresses.append(syncProg.fraction) }

            let total = controller.visibleRunningOperationsCount()
            return (total, progresses)
        }
    }

    var body: some Scene {
        Window(AppMetadata.appName, id: "main") {
            ContentView(controller: controller)
                .onAppear {
                    appDelegate.controller = controller
                }
        }
        .defaultSize(width: 1120, height: 740)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    guard controller.auth.isAuthenticated, controller.auth.canAccess(.updates) else { return }
                    controller.selectedSection = .updates
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                    Task { await controller.checkForUpdates(userInitiated: true) }
                }
                .disabled(!controller.auth.isAuthenticated || !controller.auth.canAccess(.updates))

                Button("Permission Manager…") {
                    guard controller.auth.isAuthenticated, controller.auth.canAccess(.permissions) else { return }
                    controller.selectedSection = .permissions
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                    Task { await controller.refreshPermissions() }
                }
                .disabled(!controller.auth.isAuthenticated || !controller.auth.canAccess(.permissions))

                Divider()

                Button("Sign Out\(controller.auth.currentUsername.isEmpty ? "" : " (\(controller.auth.currentUsername))")") {
                    guard controller.auth.isAuthenticated else { return }
                    if controller.hasAnyActiveOperation {
                        openWindow(id: "main")
                        NSApp.activate(ignoringOtherApps: true)
                    }
                    controller.requestSignOut()
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(!controller.auth.isAuthenticated)
            }

            CommandMenu("Bench") {
                Button("Dashboard") { navigate(.dashboard) }
                    .keyboardShortcut("1", modifiers: .command)
                    .disabled(!controller.auth.isAuthenticated || !controller.auth.canAccess(.dashboard))
                Button("Intel Target Disk Restore") { navigate(.tdmRestore) }
                    .keyboardShortcut("2", modifiers: .command)
                    .disabled(!controller.auth.isAuthenticated || !controller.auth.canAccess(.tdmRestore))
                Button("Intel T2 DFU Restore") { navigate(.intelT2DFU) }
                    .keyboardShortcut("3", modifiers: .command)
                    .disabled(!controller.auth.isAuthenticated || !controller.auth.canAccess(.intelT2DFU))
                Button("Apple Silicon (M-Series)") { navigate(.appleSilicon) }
                    .keyboardShortcut("4", modifiers: .command)
                    .disabled(!controller.auth.isAuthenticated || !controller.auth.canAccess(.appleSilicon))

                if controller.auth.isAuthenticated && !controller.auth.canAccess(.backupAndImages) && controller.auth.canAccess(.restoreImages) {
                    Button("Restore Images") { navigate(.restoreImages) }
                        .keyboardShortcut("5", modifiers: .command)
                        .disabled(!controller.auth.canAccess(.restoreImages))
                }

                if controller.auth.isAuthenticated && (
                    controller.auth.canAccess(.backupAndImages)
                    || controller.auth.canAccess(.modelRules)
                    || controller.auth.canAccess(.auditHistory)
                    || controller.auth.canAccess(.userManagement)
                ) {
                    Divider()
                    if controller.auth.canAccess(.backupAndImages) {
                        Button("Backup & Images") { navigate(.backupAndImages) }
                            .keyboardShortcut("5", modifiers: .command)
                            .disabled(!controller.auth.canAccess(.backupAndImages))
                    }
                    if controller.auth.canAccess(.modelRules) {
                        Button("Model Rules") { navigate(.modelRules) }
                            .keyboardShortcut("6", modifiers: .command)
                            .disabled(!controller.auth.canAccess(.modelRules))
                    }
                    if controller.auth.canAccess(.auditHistory) {
                        Button("Audit History") { navigate(.auditHistory) }
                            .keyboardShortcut("7", modifiers: .command)
                            .disabled(!controller.auth.canAccess(.auditHistory))
                    }
                    if controller.auth.canAccess(.userManagement) {
                        Button("User Management") { navigate(.userManagement) }
                            .keyboardShortcut("8", modifiers: .command)
                            .disabled(!controller.auth.canAccess(.userManagement))
                    }
                }

                Divider()

                Button("Scan Serial Barcode…") {
                    guard controller.auth.isAuthenticated else { return }
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                    controller.isBarcodeScannerPresented = true
                }
                .keyboardShortcut("b", modifiers: .command)
                .disabled(!controller.auth.isAuthenticated)

                Button("Panic Log Eraser…") {
                    guard controller.auth.isAuthenticated, controller.auth.canErasePanicLogs else { return }
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                    controller.openPanicLogEraser()
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(!controller.auth.isAuthenticated || !controller.auth.canErasePanicLogs)

                Divider()

                Button("Internet Recovery Rescue…") {
                    guard controller.auth.isAuthenticated, controller.auth.canUseInternetRecoveryRescue else { return }
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                    controller.internetRecoveryRescue.openWizard(
                        origin: controller.selectedSection == .intelT2DFU ? .intelT2DFU : .tdmRestore,
                        app: controller
                    )
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!controller.auth.isAuthenticated || !controller.auth.canUseInternetRecoveryRescue)

                Button("Refresh Disks & Devices") {
                    guard controller.auth.isAuthenticated else { return }
                    Task { await controller.refreshAll() }
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!controller.auth.isAuthenticated || controller.isRefreshingDisks)
            }
        }

        MenuBarExtra {
            MenuBarMonitorView(controller: controller)
                .onAppear {
                    appDelegate.controller = controller
                }
        } label: {
            if !controller.auth.isAuthenticated {
                // Lock-screen privacy: show neutral app icon/label only and hide active job progress/details.
                Label(AppMetadata.appName, systemImage: "externaldrive.connected.to.line.below")
            } else if menuBarActiveSummary.count > 0 {
                let summary = menuBarActiveSummary
                let totalCount = summary.count
                let progresses = summary.progresses
                let avgPct = progresses.isEmpty ? 0 : Int((progresses.reduce(0, +) / Double(progresses.count)) * 100)
                let labelText: String = {
                    if progresses.isEmpty {
                        return controller.internetRecoveryRescue.isActive ? "Rescue" : "\(totalCount) Active"
                    }
                    return totalCount > 1 ? "\(totalCount)× \(avgPct)%" : "\(avgPct)%"
                }()
                Label(labelText, systemImage: "externaldrive.badge.timemachine")
            } else if controller.auth.canAccess(.updates) && controller.availableUpdateRelease != nil {
                Label("Update", systemImage: "arrow.down.app.fill")
            } else {
                Label(AppMetadata.appName, systemImage: "externaldrive.connected.to.line.below")
            }
        }
        .menuBarExtraStyle(.window)
    }

    private func navigate(_ section: AppSection) {
        guard controller.auth.isAuthenticated, controller.auth.canAccess(section) else { return }
        controller.selectedSection = section
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}
