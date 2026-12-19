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
            List(selection: $controller.selectedSection) {
                Section("Restore & Deploy") {
                    sidebarRow(.dashboard)
                    sidebarRow(.tdmRestore)
                    sidebarRow(.intelT2DFU)
                    sidebarRow(.appleSilicon)
                }

                Section("Library & Bench Tools") {
                    sidebarRow(.backupAndImages)
                    sidebarRow(.modelRules)
                    sidebarRow(.auditHistory)
                }

                Section("System") {
                    sidebarRow(.permissions)
                    sidebarRow(.updates)
                    sidebarRow(.settings)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 215, ideal: 240, max: 275)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 6) {
                    Divider()
                    HStack(spacing: 8) {
                        Image("AppLogo")
                            .resizable()
                            .interpolation(.high)
                            .scaledToFit()
                            .frame(width: 28, height: 28)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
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
            .safeAreaInset(edge: .top, spacing: 0) {
                if let banner = controller.statusBanner {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(.blue)
                        Text(banner)
                            .font(.callout)
                            .textSelection(.enabled)
                        Spacer()
                        Button("Dismiss") {
                            controller.statusBanner = nil
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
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
        .frame(minWidth: 980, minHeight: 650)
        .sheet(isPresented: Binding(get: { controller.internetRecoveryRescue.isSheetPresented }, set: { controller.internetRecoveryRescue.isSheetPresented = $0 })) {
            InternetRecoveryRescueSheet()
                .environment(controller)
        }
        .task {
            if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
                await controller.refreshAll()
            }
        }
    }

    private func sidebarRow(_ section: AppSection) -> some View {
        Label {
            HStack {
                Text(section.rawValue)
                Spacer()
                if section == .tdmRestore && !controller.tdmCandidateDisks.isEmpty {
                    badge("\(controller.tdmCandidateDisks.count)", color: .blue)
                } else if section == .intelT2DFU && !controller.intelT2DFU.devices.isEmpty {
                    badge("\(controller.intelT2DFU.devices.count)", color: .orange)
                } else if section == .appleSilicon && !controller.appleSilicon.devices.isEmpty {
                    badge("\(controller.appleSilicon.devices.count)", color: .indigo)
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
