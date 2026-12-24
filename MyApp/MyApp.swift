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

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let controller, controller.hasAnyActiveOperation, !controller.isUpdating else {
            return .terminateNow
        }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Active Imaging, DFU, or Rescue Operations Are Running"
        let totalActive = max(1, controller.totalRunningOperationsCount)
        alert.informativeText = "\(totalActive) operation(s) are currently running (TDM, Intel T2 DFU, M-Series DFU, Rescue, or Sync). Quitting now may leave a target Mac or image incomplete."
        alert.addButton(withTitle: "Keep Running")
        alert.addButton(withTitle: "Cancel Operations & Quit")

        let response = alert.runModal()
        if response == .alertSecondButtonReturn {
            Task { @MainActor in
                await controller.cancelAllJobs()
                controller.appleSilicon.cancelAllActive()
                for job in controller.intelT2DFU.runningJobs {
                    controller.intelT2DFU.cancelJob(job)
                }
                controller.intelT2DFU.cancelFirmwareDownload()
                if controller.internetRecoveryRescue.isActive {
                    controller.internetRecoveryRescue.cancelRescue(app: controller)
                }
                if controller.isSyncingImages {
                    controller.cancelSync()
                }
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

                if controller.auth.isAuthenticated && !controller.auth.isAdmin {
                    Button("Restore Images") { navigate(.restoreImages) }
                        .keyboardShortcut("5", modifiers: .command)
                        .disabled(!controller.auth.canAccess(.restoreImages))
                }

                if controller.auth.isAuthenticated && controller.auth.isAdmin {
                    Divider()
                    Button("Backup & Images") { navigate(.backupAndImages) }
                        .keyboardShortcut("5", modifiers: .command)
                        .disabled(!controller.auth.canAccess(.backupAndImages))
                    Button("Model Rules") { navigate(.modelRules) }
                        .keyboardShortcut("6", modifiers: .command)
                        .disabled(!controller.auth.canAccess(.modelRules))
                    Button("Audit History") { navigate(.auditHistory) }
                        .keyboardShortcut("7", modifiers: .command)
                        .disabled(!controller.auth.canAccess(.auditHistory))
                    Button("User Management") { navigate(.userManagement) }
                        .keyboardShortcut("8", modifiers: .command)
                        .disabled(!controller.auth.canAccess(.userManagement))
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

                Divider()

                Button("Internet Recovery Rescue…") {
                    guard controller.auth.isAuthenticated, controller.auth.canAccess(.tdmRestore) else { return }
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                    controller.internetRecoveryRescue.openWizard(
                        origin: controller.selectedSection == .intelT2DFU ? .intelT2DFU : .tdmRestore,
                        app: controller
                    )
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!controller.auth.isAuthenticated || !controller.auth.canAccess(.tdmRestore))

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
            if controller.hasAnyActiveOperation {
                let progresses = controller.runningJobs.map(\.progress)
                    + controller.appleSilicon.runningJobs.map(\.progress)
                    + controller.intelT2DFU.runningJobs.map(\.progress)
                let totalCount = max(1, controller.totalRunningOperationsCount)
                let avgPct = progresses.isEmpty ? 0 : Int((progresses.reduce(0, +) / Double(progresses.count)) * 100)
                let labelText: String = {
                    if progresses.isEmpty {
                        return controller.internetRecoveryRescue.isActive ? "Rescue" : "\(totalCount) Active"
                    }
                    return totalCount > 1 ? "\(totalCount)× \(avgPct)%" : "\(avgPct)%"
                }()
                Label(labelText, systemImage: "externaldrive.badge.timemachine")
            } else if !controller.auth.isAuthenticated {
                Label("Locked", systemImage: "lock.fill")
            } else if controller.auth.isAdmin && controller.availableUpdateRelease != nil {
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
