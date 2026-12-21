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
            .navigationSplitViewColumnWidth(min: 215, ideal: 238, max: 270)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 6) {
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

    private func isSectionActive(_ section: AppSection) -> Bool {
        switch section {
        case .tdmRestore:
            return controller.runningJobs.contains { $0.category == .tdmRestore }
        case .intelT2DFU:
            return !controller.intelT2DFU.runningJobs.isEmpty || controller.intelT2DFU.isDownloadingFirmware
        case .appleSilicon:
            return !controller.appleSilicon.runningJobs.isEmpty || controller.appleSilicon.isDownloadingIPSW || controller.appleSilicon.isRunningOOBE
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

#Preview {
    ContentView(controller: AppController())
}
