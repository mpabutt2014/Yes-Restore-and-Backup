//
//  ContentView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import SwiftUI

struct ContentView: View {
    @Bindable var controller: AppController

    var body: some View {
        NavigationSplitView {
            List(AppSection.allCases, selection: $controller.selectedSection) { section in
                Label {
                    HStack {
                        Text(section.rawValue)
                        Spacer()
                        if section == .tdmRestore && !controller.tdmCandidateDisks.isEmpty {
                            badge("\(controller.tdmCandidateDisks.count)", color: .blue)
                        } else if section == .permissions && controller.permissionsActionRequiredCount > 0 {
                            badge("\(controller.permissionsActionRequiredCount)", color: .orange)
                        } else if section == .updates && controller.availableUpdateRelease != nil {
                            badge("NEW", color: .green)
                        }
                    }
                } icon: {
                    Image(systemName: section.systemImage)
                }
                .tag(section)
            }
            .navigationSplitViewColumnWidth(min: 205, ideal: 230, max: 265)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    Divider()
                    Text("\(AppMetadata.appName) v\(AppUpdateService.currentAppVersion)")
                        .font(.caption.bold())
                    Text(AppMetadata.author)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(10)
            }
        } detail: {
            switch controller.selectedSection {
            case .dashboard:
                DashboardView(controller: controller)
            case .tdmRestore:
                TargetDiskRestoreView(controller: controller)
            case .backupAndImages:
                BackupAndImagesView(controller: controller)
            case .modelRules:
                ModelRulesView(controller: controller)
            case .auditHistory:
                AuditHistoryView(controller: controller)
            case .permissions:
                PermissionsView(controller: controller)
            case .updates:
                AppUpdaterView(controller: controller)
            case .settings:
                SettingsAndCLIView(controller: controller)
            }
        }
        .frame(minWidth: 960, minHeight: 640)
        .task {
            if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
                await controller.refreshAll()
            }
        }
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

#Preview {
    ContentView(controller: AppController())
}
