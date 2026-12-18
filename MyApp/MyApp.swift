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
        guard let controller, (controller.hasRunningJob || controller.appleSilicon.hasRunningJob), !controller.isUpdating else {
            return .terminateNow
        }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Active Imaging or Backup Jobs Are Running"
        let totalActive = controller.runningJobsCount + controller.appleSilicon.runningJobs.count + (controller.appleSilicon.isDownloadingIPSW ? 1 : 0)
        alert.informativeText = "\(totalActive) job(s) are currently running. Quitting now may leave a target drive, M-Series DFU restore, or image incomplete."
        alert.addButton(withTitle: "Keep Running")
        alert.addButton(withTitle: "Cancel Jobs & Quit")

        let response = alert.runModal()
        if response == .alertSecondButtonReturn {
            Task { @MainActor in
                await controller.cancelAllJobs()
                controller.appleSilicon.cancelAllActive()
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
                    controller.selectedSection = .updates
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                    Task { await controller.checkForUpdates(userInitiated: true) }
                }
                Button("Permission Manager…") {
                    controller.selectedSection = .permissions
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                    Task { await controller.refreshPermissions() }
                }
            }
        }

        MenuBarExtra {
            MenuBarMonitorView(controller: controller)
                .onAppear {
                    appDelegate.controller = controller
                }
        } label: {
            if controller.hasRunningJob {
                let running = controller.runningJobs
                let avgPct = Int((running.map(\.progress).reduce(0, +) / Double(max(1, running.count))) * 100)
                let labelText = running.count > 1 ? "\(running.count)× \(avgPct)%" : "\(avgPct)%"
                Label(labelText, systemImage: "externaldrive.badge.timemachine")
            } else if controller.availableUpdateRelease != nil {
                Label("Update", systemImage: "arrow.down.app.fill")
            } else {
                Label(AppMetadata.appName, systemImage: "externaldrive.connected.to.line.below")
            }
        }
        .menuBarExtraStyle(.window)
    }
}
