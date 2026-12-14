//
//  MyApp.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import SwiftUI

@main
struct YesRestoreBackupApp: App {
    @State private var controller = AppController()

    var body: some Scene {
        WindowGroup(AppMetadata.appName, id: "main") {
            ContentView(controller: controller)
        }
        .defaultSize(width: 1120, height: 740)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    controller.selectedSection = .updates
                    Task { await controller.checkForUpdates(userInitiated: true) }
                }
                Button("Permission Manager…") {
                    controller.selectedSection = .permissions
                    Task { await controller.refreshPermissions() }
                }
            }
        }

        MenuBarExtra {
            MenuBarMonitorView(controller: controller)
        } label: {
            if controller.activeJob.isRunning {
                Label("\(Int(controller.activeJob.progress * 100))%", systemImage: "externaldrive.badge.timemachine")
            } else if controller.availableUpdateRelease != nil {
                Label("Update", systemImage: "arrow.down.app.fill")
            } else {
                Label(AppMetadata.appName, systemImage: "externaldrive.connected.to.line.below")
            }
        }
        .menuBarExtraStyle(.window)
    }
}
