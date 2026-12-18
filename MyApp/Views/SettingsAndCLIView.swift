//
//  SettingsAndCLIView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import AppKit
import SwiftUI

struct SettingsAndCLIView: View {
    @Bindable var controller: AppController

    private var bundledCLIPath: String {
        Bundle.main.url(forResource: "macdeploy", withExtension: "sh")?.path ?? "Not found"
    }

    private func quoted(_ path: String) -> String {
        CommandExecutionService.shellQuote(path)
    }

    private var driveCLI: String {
        quoted("\(controller.activeDrivePath)/macdeploy")
    }

    private var driveQuoted: String {
        quoted(controller.activeDrivePath)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                GroupBox("General Configuration & Dual Workspace") {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Host Mac Workspace:")
                                .frame(width: 165, alignment: .trailing)
                            Text(controller.hostWorkspacePath)
                                .font(.system(.body, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button("Change…") { controller.pickHostWorkspaceFolder() }
                                .disabled(controller.hasRunningJob || controller.isSyncingImages)
                        }

                        HStack {
                            Text("External Imaging Drive:")
                                .frame(width: 165, alignment: .trailing)
                            Text(controller.externalDrivePath)
                                .font(.system(.body, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button("Change…") { controller.pickDriveFolder() }
                                .disabled(controller.hasRunningJob || controller.isSyncingImages)
                        }

                        HStack {
                            Text("Active Library:")
                                .frame(width: 165, alignment: .trailing)
                            Picker("Active Library", selection: Binding(
                                get: { controller.activeWorkspaceMode },
                                set: { mode in Task { await controller.switchActiveWorkspace(to: mode) } }
                            )) {
                                ForEach(WorkspaceMode.allCases) { mode in
                                    Text(mode.rawValue).tag(mode)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(width: 240)
                            .disabled(controller.hasRunningJob || controller.isSyncingImages)
                            Spacer()
                        }

                        Divider()

                        HStack {
                            Text("Default DMG Format:")
                                .frame(width: 165, alignment: .trailing)
                            Picker("Default Format", selection: $controller.defaultFormat) {
                                ForEach(DMGCompressionFormat.allCases) { fmt in
                                    Text(fmt.displayLabel).tag(fmt)
                                }
                            }
                            .labelsHidden()
                        }

                        HStack {
                            Text("Saved Job Logs:")
                                .frame(width: 165, alignment: .trailing)
                            Text("\(controller.savedJobLogs.count) archived run(s)")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                controller.openSavedJobLogsFolder()
                            } label: {
                                Label("Open Logs Folder", systemImage: "folder")
                            }
                        }

                        HStack {
                            Text("Zero-Prompt Access:")
                                .frame(width: 165, alignment: .trailing)
                            Text(controller.isZeroPromptAccessActive ? "Active (zero password prompts during backup/restore)" : "Not enabled (prompts per job)")
                                .font(.callout)
                                .foregroundStyle(controller.isZeroPromptAccessActive ? .green : .orange)
                            Spacer()
                            Button(controller.isZeroPromptAccessActive ? "Manage…" : "Enable One-Time…") {
                                controller.selectedSection = .permissions
                            }
                        }

                        Toggle("Dry-Run Safe Simulation Mode (simulates destructive commands without altering disks)", isOn: $controller.dryRunMode)
                    }
                    .padding(8)
                }

                GroupBox("macOS Recovery & Host Terminal Quick Reference (Intel Macs)") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("After deploying to your External Drive, boot any Intel Mac (2013–2020) into macOS Recovery (Command + R), open Terminal, and run:")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        commandRow(label: "Interactive Recovery Menu", command: driveCLI)
                        commandRow(label: "Auto-Restore Latest OS", command: "\(driveCLI) restore --yes")
                        commandRow(label: "TDM Restore + Locked Erase & Strict Verify", command: "sudo \(driveCLI) tdm --disk /dev/diskN --model MacBookPro16,1 --force-erase-locked --verify --yes")
                        commandRow(label: "Repair Intel Boot (5s apfs.efi Jumpstart + Bless — Fixes '?' Folder)", command: "sudo \(driveCLI) repair-intel-boot --disk /dev/diskN --yes")
                        commandRow(label: "Automated Master Multi-Boot Bench Drive Builder", command: "sudo \(driveCLI) build-master-drive --disk /dev/diskN --plan /path/to/plan.tsv --yes")
                        commandRow(label: "ASR Backup Capture (Clean OOBE in Image)", command: "sudo \(driveCLI) backup --drive \(driveQuoted) --source \"/Volumes/Macintosh HD\" --out \(quoted("\(controller.activeDrivePath)/imgs/Sequoia_Master.dmg")) --format ULFO --clean-oobe --yes")
                        commandRow(label: "Hardware & OS Diagnostics", command: "\(driveCLI) info")
                        commandRow(label: "Safe 'Hello' Screen Sysprep (On Target Mac)", command: "sudo \(driveCLI) sysprep --shutdown")
                        commandRow(label: "Remote OOBE Reset (Mounted Volume)", command: "sudo \(driveCLI) reset-oobe --volume \"/Volumes/Macintosh HD\" --yes")
                        commandRow(label: "Re-compress DMG (ULFO / UDZO + ASR Scan)", command: "\(driveCLI) recompress --image \(quoted("\(controller.activeDrivePath)/imgs/Sequoia.dmg")) --format ULFO")
                        commandRow(label: "Download Verified Master Restore DMG (Resumable)", command: "\(driveCLI) fetch-master --url https://your-host/Sequoia_Master.dmg --drive \(driveQuoted)")
                        commandRow(label: "Download Official Apple Installer (.app Only)", command: "\(driveCLI) fetch-installer --version 15.4")
                        commandRow(label: "Prepare External Hard Drive & Open macOS Installer (SIP-Safe GUI)", command: "\(driveCLI) install-os --installer \"/Applications/Install macOS Sequoia.app\" --disk /dev/diskN --mode gui --volume-name \"Macintosh HD\" --yes")
                        commandRow(label: "Direct Headless CLI Install to External Hard Drive (startosinstall)", command: "sudo \(driveCLI) install-os --installer \"/path/to/InstallAssistant.pkg\" --disk /dev/diskN --mode cli --volume-name \"Macintosh HD\" --yes")
                        commandRow(label: "Bootable External Drive / USB (Whole Disk)", command: "sudo \(driveCLI) create-usb --installer \"/Applications/Install macOS Monterey.app\" --disk /dev/diskN --yes")
                        commandRow(label: "Bootable Installer on Single External Partition", command: "sudo \(driveCLI) create-usb --installer \"/Applications/Install macOS Monterey.app\" --volume \"/Volumes/MyPartition\" --yes")
                        commandRow(label: "Bundled CLI Inside .app", command: quoted(bundledCLIPath))
                    }
                    .padding(8)
                }

                GroupBox("About \(AppMetadata.appName)") {
                    HStack(alignment: .center, spacing: 14) {
                        Image("AppLogo")
                            .resizable()
                            .interpolation(.high)
                            .scaledToFit()
                            .frame(width: 56, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .shadow(color: .black.opacity(0.15), radius: 3, y: 1)

                        VStack(alignment: .leading, spacing: 5) {
                            Text("\(AppMetadata.appName) — Version \(AppUpdateService.currentAppVersion)")
                                .font(.headline)
                            Text("Developed by \(AppMetadata.author)")
                                .font(.subheadline.weight(.semibold))
                            Text("Standalone Intel Mac (x86_64) & Apple Silicon (M-Series) Deployment Workbench: Mixed-Model Parallel Target Disk Mode Restore with Native Intel apfs.efi Jumpstart Embedding, Host↔Drive Two-Way Image Sync, Automated Master Multi-Boot Bench Drive Builder, Parallel ASR Backup Capture, Apple Silicon DFU/VDM & Host Cache, Locked SSD Security Erase & Batch PDF QC Reporting Engine. Zero third-party dependencies.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                }
            }
            .padding(20)
        }
        .navigationTitle("Settings & CLI Reference")
    }

    private func commandRow(label: String, command: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.caption.bold())
                Text(command)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Spacer()
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help("Copy command")
        }
        .padding(8)
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}
