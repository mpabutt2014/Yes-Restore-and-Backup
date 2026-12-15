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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                GroupBox("General Configuration") {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Active Imaging Drive:")
                                .frame(width: 150, alignment: .trailing)
                            Text(controller.activeDrivePath)
                                .font(.system(.body, design: .monospaced))
                            Spacer()
                            Button("Change…") { controller.pickDriveFolder() }
                        }

                        HStack {
                            Text("Default DMG Format:")
                                .frame(width: 150, alignment: .trailing)
                            Picker("Default Format", selection: $controller.defaultFormat) {
                                ForEach(DMGCompressionFormat.allCases) { fmt in
                                    Text(fmt.displayLabel).tag(fmt)
                                }
                            }
                            .labelsHidden()
                        }

                        HStack {
                            Text("Saved Job Logs:")
                                .frame(width: 150, alignment: .trailing)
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

                        Toggle("Dry-Run Safe Simulation Mode (simulates destructive commands without altering disks)", isOn: $controller.dryRunMode)
                    }
                    .padding(8)
                }

                GroupBox("macOS Recovery & Host Terminal Quick Reference (Intel Macs)") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("After clicking 'Deploy App & Recovery CLI to Drive' on the Dashboard, boot any Intel Mac (2013–2020) into macOS Recovery (Command + R), open Terminal, and run:")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        commandRow(label: "Interactive Recovery Menu", command: "\(controller.activeDrivePath)/macdeploy")
                        commandRow(label: "Auto-Restore Latest OS", command: "\(controller.activeDrivePath)/macdeploy restore --yes")
                        commandRow(label: "TDM Restore + Locked Erase & Strict Verify", command: "sudo \(controller.activeDrivePath)/macdeploy tdm --disk /dev/diskN --model MacBookPro16,1 --force-erase-locked --verify --yes")
                        commandRow(label: "ASR Backup Capture (Clean OOBE in Image)", command: "sudo \(controller.activeDrivePath)/macdeploy backup --drive \(controller.activeDrivePath) --source \"/Volumes/Macintosh HD\" --out \(controller.activeDrivePath)/imgs/Sequoia_Master.dmg --format ULFO --clean-oobe --yes")
                        commandRow(label: "Hardware & OS Diagnostics", command: "\(controller.activeDrivePath)/macdeploy info")
                        commandRow(label: "Safe 'Hello' Screen Sysprep (On Target Mac)", command: "sudo \(controller.activeDrivePath)/macdeploy sysprep --shutdown")
                        commandRow(label: "Remote OOBE Reset (Mounted Volume)", command: "sudo \(controller.activeDrivePath)/macdeploy reset-oobe --volume /Volumes/Macintosh\\ HD --yes")
                        commandRow(label: "Re-compress DMG (ULFO / UDZO + ASR Scan)", command: "\(controller.activeDrivePath)/macdeploy recompress --image \(controller.activeDrivePath)/imgs/Sequoia.dmg --format ULFO")
                        commandRow(label: "Download Verified Master Restore DMG (Resumable)", command: "\(controller.activeDrivePath)/macdeploy fetch-master --url https://your-host/Sequoia_Master.dmg --drive \(controller.activeDrivePath)")
                        commandRow(label: "Download Official Apple Installer (.app Only)", command: "\(controller.activeDrivePath)/macdeploy fetch-installer --version 15.4")
                        commandRow(label: "Prepare External Hard Drive & Open macOS Installer (SIP-Safe GUI)", command: "\(controller.activeDrivePath)/macdeploy install-os --installer \"/Applications/Install macOS Sequoia.app\" --disk /dev/diskN --mode gui --volume-name \"Macintosh HD\" --yes")
                        commandRow(label: "Direct Headless CLI Install to External Hard Drive (startosinstall)", command: "sudo \(controller.activeDrivePath)/macdeploy install-os --installer \"/path/to/InstallAssistant.pkg\" --disk /dev/diskN --mode cli --volume-name \"Macintosh HD\" --yes")
                        commandRow(label: "Bootable External Drive / USB (Whole Disk or Single Partition)", command: "sudo \(controller.activeDrivePath)/macdeploy create-usb --installer \"/Applications/Install macOS Monterey.app\" --disk /dev/diskN --yes  # or --volume \"/Volumes/MyPartition\"")
                        commandRow(label: "Bundled CLI Inside .app", command: bundledCLIPath)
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
                            Text("\(AppMetadata.appName) — Version \(AppMetadata.version)")
                                .font(.headline)
                            Text("Developed by \(AppMetadata.author)")
                                .font(.subheadline.weight(.semibold))
                            Text("Standalone Intel Mac (x86_64) Mixed-Model Parallel Target Disk Mode Restore, Parallel ASR Backup Capture, Resumable Master DMG Downloader, Local .app/.pkg/.dmg Installer & Bootable USB Builder, Locked SSD Security Erase & Batch PDF QC Reporting Engine. Zero third-party dependencies.")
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
