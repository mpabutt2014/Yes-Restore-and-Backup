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

                        Toggle("Dry-Run Safe Simulation Mode (simulates destructive commands without altering disks)", isOn: $controller.dryRunMode)
                    }
                    .padding(8)
                }

                GroupBox("macOS Recovery Terminal Quick Reference (Intel Macs)") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("After clicking 'Deploy App & Recovery CLI to Drive' on the Dashboard, boot any Intel Mac (2013–2020) into macOS Recovery (Command + R), open Terminal, and run:")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        commandRow(label: "Interactive Recovery Menu", command: "\(controller.activeDrivePath)/macdeploy")
                        commandRow(label: "Auto-Restore Latest OS", command: "\(controller.activeDrivePath)/macdeploy restore --yes")
                        commandRow(label: "Hardware & OS Diagnostics", command: "\(controller.activeDrivePath)/macdeploy info")
                        commandRow(label: "Safe 'Hello' Screen Sysprep", command: "sudo \(controller.activeDrivePath)/macdeploy sysprep --shutdown")
                        commandRow(label: "Bundled CLI Inside .app", command: bundledCLIPath)
                    }
                    .padding(8)
                }

                GroupBox("About \(AppMetadata.appName)") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(AppMetadata.appName) — Version \(AppMetadata.version)")
                            .font(.headline)
                        Text("Developed by \(AppMetadata.author)")
                            .font(.subheadline.weight(.semibold))
                        Text("Standalone Intel Mac (x86_64) Restore, Target Disk Mode, ASR SSV Backup & Official macOS Downloader Engine. Works independently in macOS and macOS Recovery with zero third-party dependencies.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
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
