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
    @State private var cliSearchText: String = ""
    @State private var copiedCommandID: String?
    @State private var expandedGroups: Set<String> = ["Restore & Boot Repair"]
    @State private var webhookDraft: CompletionWebhookConfig = .default
    @State private var isTestingWebhook: Bool = false

    private var hasUnsavedWebhookChanges: Bool {
        var normalizedDraft = webhookDraft
        normalizedDraft.endpointURL = webhookDraft.endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        normalizedDraft.authBearerToken = webhookDraft.authBearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalizedDraft != controller.completionWebhookConfig
    }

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

    private struct CLICommandItem: Identifiable {
        let id: String
        let label: String
        let command: String
    }

    private struct CLICommandGroup: Identifiable {
        let id: String
        let icon: String
        let items: [CLICommandItem]
    }

    private var cliGroups: [CLICommandGroup] {
        [
            CLICommandGroup(
                id: "Restore & Boot Repair",
                icon: "bolt.horizontal.circle",
                items: [
                    CLICommandItem(id: "menu", label: "Interactive Recovery Menu", command: driveCLI),
                    CLICommandItem(id: "auto-restore", label: "Auto-Restore Latest OS", command: "\(driveCLI) restore --yes"),
                    CLICommandItem(id: "tdm", label: "TDM Restore + Locked Erase & Strict Verify", command: "sudo \(driveCLI) tdm --disk /dev/diskN --model MacBookPro16,1 --force-erase-locked --verify --yes"),
                    CLICommandItem(id: "repair-boot", label: "Repair Intel Boot (5s apfs.efi Jumpstart + Bless — Fixes '?' Folder)", command: "sudo \(driveCLI) repair-intel-boot --disk /dev/diskN --yes"),
                    CLICommandItem(id: "info", label: "Hardware & OS Diagnostics", command: "\(driveCLI) info")
                ]
            ),
            CLICommandGroup(
                id: "Backup, Sysprep & OOBE",
                icon: "externaldrive.badge.plus",
                items: [
                    CLICommandItem(id: "backup", label: "ASR Backup Capture (Clean OOBE in Image)", command: "sudo \(driveCLI) backup --drive \(driveQuoted) --source \"/Volumes/Macintosh HD\" --out \(quoted("\(controller.activeDrivePath)/imgs/Sequoia_Master.dmg")) --format ULFO --clean-oobe --yes"),
                    CLICommandItem(id: "sysprep", label: "Safe 'Hello' Screen Sysprep (On Target Mac)", command: "sudo \(driveCLI) sysprep --shutdown"),
                    CLICommandItem(id: "reset-oobe", label: "Remote OOBE Reset (Mounted Volume)", command: "sudo \(driveCLI) reset-oobe --volume \"/Volumes/Macintosh HD\" --yes"),
                    CLICommandItem(id: "recompress", label: "Re-compress DMG (ULFO / UDZO + ASR Scan)", command: "\(driveCLI) recompress --image \(quoted("\(controller.activeDrivePath)/imgs/Sequoia.dmg")) --format ULFO")
                ]
            ),
            CLICommandGroup(
                id: "Installers, USB & Master Drive",
                icon: "internaldrive.fill",
                items: [
                    CLICommandItem(id: "master-drive", label: "Automated Master Multi-Boot Bench Drive Builder", command: "sudo \(driveCLI) build-master-drive --disk /dev/diskN --plan /path/to/plan.tsv --yes"),
                    CLICommandItem(id: "fetch-master", label: "Download Verified Master Restore DMG (Resumable)", command: "\(driveCLI) fetch-master --url https://your-host/Sequoia_Master.dmg --drive \(driveQuoted)"),
                    CLICommandItem(id: "fetch-inst", label: "Download Official Apple Installer (.app Only)", command: "\(driveCLI) fetch-installer --version 15.4"),
                    CLICommandItem(id: "install-gui", label: "Prepare External Hard Drive & Open macOS Installer (SIP-Safe GUI)", command: "\(driveCLI) install-os --installer \"/Applications/Install macOS Sequoia.app\" --disk /dev/diskN --mode gui --volume-name \"Macintosh HD\" --yes"),
                    CLICommandItem(id: "install-cli", label: "Direct Headless CLI Install to External Hard Drive (startosinstall)", command: "sudo \(driveCLI) install-os --installer \"/path/to/InstallAssistant.pkg\" --disk /dev/diskN --mode cli --volume-name \"Macintosh HD\" --yes"),
                    CLICommandItem(id: "usb-whole", label: "Bootable External Drive / USB (Whole Disk)", command: "sudo \(driveCLI) create-usb --installer \"/Applications/Install macOS Monterey.app\" --disk /dev/diskN --yes"),
                    CLICommandItem(id: "usb-part", label: "Bootable Installer on Single External Partition", command: "sudo \(driveCLI) create-usb --installer \"/Applications/Install macOS Monterey.app\" --volume \"/Volumes/MyPartition\" --yes"),
                    CLICommandItem(id: "bundled", label: "Bundled CLI Inside .app", command: quoted(bundledCLIPath))
                ]
            )
        ]
    }

    private func filteredItems(for group: CLICommandGroup) -> [CLICommandItem] {
        let q = cliSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return group.items }
        return group.items.filter {
            $0.label.localizedCaseInsensitiveContains(q) || $0.command.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                generalConfigCard
                if controller.auth.isAdmin {
                    completionWebhookCard
                }
                cliReferenceCard
                aboutCard
            }
            .padding(20)
        }
        .navigationTitle("Settings & CLI Reference")
        .onAppear {
            webhookDraft = controller.completionWebhookConfig
        }
        .onChange(of: controller.completionWebhookConfig) { _, updated in
            webhookDraft = updated
        }
    }

    private var generalConfigCard: some View {
        GroupBox("General Configuration & Dual Workspace") {
            VStack(alignment: .leading, spacing: 12) {
                if controller.hasAnyActiveOperation {
                    InlineNoticeBar(
                        icon: "lock.fill",
                        message: "Workspace paths and active library are locked while a bench operation is running.",
                        tone: .warning
                    )
                }

                HStack(spacing: 8) {
                    Text("Host Mac Workspace:")
                        .frame(width: 160, alignment: .trailing)
                    Text(controller.hostWorkspacePath)
                        .font(.system(.callout, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Spacer()
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: controller.hostWorkspacePath)])
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(.borderless)
                    .help("Reveal Host Workspace in Finder")
                    .accessibilityLabel("Reveal Host Workspace in Finder")
                    Button("Change…") { controller.pickHostWorkspaceFolder() }
                        .disabled(controller.hasAnyActiveOperation)
                }

                HStack(spacing: 8) {
                    Text("External Imaging Drive:")
                        .frame(width: 160, alignment: .trailing)
                    Text(controller.externalDrivePath)
                        .font(.system(.callout, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Spacer()
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: controller.externalDrivePath)])
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(.borderless)
                    .help("Reveal External Drive in Finder")
                    .accessibilityLabel("Reveal External Drive in Finder")
                    Button("Change…") { controller.pickDriveFolder() }
                        .disabled(controller.hasAnyActiveOperation)
                }

                HStack(spacing: 8) {
                    Text("Active Library:")
                        .frame(width: 160, alignment: .trailing)
                    Picker("Active Library", selection: Binding(
                        get: { controller.activeWorkspaceMode },
                        set: { mode in Task { await controller.switchActiveWorkspace(to: mode) } }
                    )) {
                        ForEach(WorkspaceMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .accessibilityLabel("Active Library")
                    .pickerStyle(.segmented)
                    .frame(width: 240)
                    .disabled(controller.hasAnyActiveOperation)
                    Spacer()
                }

                Divider()

                HStack(spacing: 8) {
                    Text("Default DMG Format:")
                        .frame(width: 160, alignment: .trailing)
                    Picker("Default Format", selection: $controller.defaultFormat) {
                        ForEach(DMGCompressionFormat.allCases) { fmt in
                            Text(fmt.displayLabel).tag(fmt)
                        }
                    }
                    .labelsHidden()
                    .accessibilityLabel("Default DMG Format")
                    .frame(maxWidth: 320)
                    Spacer()
                }

                HStack(spacing: 8) {
                    Text("Saved Job Logs:")
                        .frame(width: 160, alignment: .trailing)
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

                HStack(spacing: 8) {
                    Text("Zero-Prompt Access:")
                        .frame(width: 160, alignment: .trailing)
                    StatusPill(
                        text: controller.isZeroPromptAccessActive ? "Active (Zero Prompts)" : "Not Enabled",
                        color: controller.isZeroPromptAccessActive ? .green : .orange
                    )
                    Spacer()
                    Button(controller.isZeroPromptAccessActive ? "Manage…" : "Enable One-Time…") {
                        controller.selectedSection = .permissions
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text("Completion Alerts:")
                            .frame(width: 160, alignment: .trailing)
                        Toggle("Audio chime when a Mac finishes (TDM / T2 / M-Series)", isOn: $controller.completionChimeEnabled)
                        Spacer()
                    }
                    HStack(spacing: 8) {
                        Text("")
                            .frame(width: 160, alignment: .trailing)
                        Toggle("Spoken voice alert (\"Ready to unplug\") for multi-Mac benches", isOn: $controller.completionVoiceEnabled)
                        Spacer()
                        Button {
                            BenchCompletionAlertService.shared.announceCompletion(
                                deviceLabel: "Sample MacBook Pro",
                                modeLabel: "TDM Restore",
                                succeeded: true
                            )
                        } label: {
                            Label("Test Alert", systemImage: "speaker.wave.2")
                        }
                        .controlSize(.small)
                    }
                }

                Divider()

                HStack(spacing: 10) {
                    Toggle("Dry-Run Safe Simulation Mode (simulates destructive commands without altering disks)", isOn: $controller.dryRunMode)
                    Spacer()
                    if controller.dryRunMode {
                        StatusPill(text: "SIMULATION ACTIVE", color: .orange, icon: "shield.checkered")
                    }
                }
            }
            .padding(8)
        }
    }

    private var completionWebhookCard: some View {
        let trimmedURL = webhookDraft.endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let isURLInvalid = !trimmedURL.isEmpty && !webhookDraft.hasValidHTTPSURL
        let isArmed = controller.completionWebhookConfig.isEnabled && controller.completionWebhookConfig.hasValidHTTPSURL

        return GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.up.right.square.fill")
                        .foregroundStyle(isArmed ? .green : .blue)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text("Completion Webhook / ERP / Google Sheets Sync")
                                .font(.headline)
                            StatusPill(
                                text: isArmed ? "ARMED" : (controller.completionWebhookConfig.isEnabled ? "URL REQUIRED" : "DISABLED"),
                                color: isArmed ? .green : (controller.completionWebhookConfig.isEnabled ? .orange : .secondary)
                            )
                        }
                        Text("Automatically POST signed JSON completion events (serial, model, OS, duration, operator, and optional Hardware QC) to your ERP, Google Apps Script, Zapier, or workshop server.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                if let statusMsg = controller.lastWebhookStatus, !statusMsg.isEmpty {
                    InlineNoticeBar(
                        icon: webhookStatusIcon(for: statusMsg),
                        message: statusMsg,
                        tone: webhookStatusTone(for: statusMsg)
                    ) {
                        Button {
                            controller.lastWebhookStatus = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Dismiss webhook status")
                    }
                }

                HStack(spacing: 8) {
                    Text("Webhook Dispatch:")
                        .frame(width: 160, alignment: .trailing)
                    Toggle("Enable automatic JSON POST on every completed job", isOn: $webhookDraft.isEnabled)
                    Spacer()
                }

                HStack(spacing: 8) {
                    Text("Endpoint URL:")
                        .frame(width: 160, alignment: .trailing)
                    TextField("https://erp.yourshop.com/api/mac-qc  or  http://localhost:8080/hook", text: $webhookDraft.endpointURL)
                        .textFieldStyle(.roundedBorder)
                }

                if isURLInvalid {
                    HStack(spacing: 6) {
                        Text("")
                            .frame(width: 160, alignment: .trailing)
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Text("HTTPS is enforced for remote endpoints (http:// is allowed only for localhost / 127.0.0.1).")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }

                HStack(spacing: 8) {
                    Text("Bearer Token:")
                        .frame(width: 160, alignment: .trailing)
                    SecureField("Optional API / Bearer token (stored securely in macOS Keychain)", text: $webhookDraft.authBearerToken)
                        .textFieldStyle(.roundedBorder)
                }

                HStack(spacing: 8) {
                    Text("Payload & Printing:")
                        .frame(width: 160, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Include Hardware QC snapshot (SSD SMART, Battery health, Activation Lock)", isOn: $webhookDraft.includeHardwareQC)
                        Toggle("Auto-print 2.25\" × 1.25\" thermal QR QC sticker on successful restore", isOn: $webhookDraft.autoPrintQRStickerOnSuccess)
                    }
                    Spacer()
                }

                HStack(spacing: 8) {
                    Label("Bearer tokens are stored in macOS Keychain (never in UserDefaults or CSV logs). HTTPS (or localhost) is enforced.", systemImage: "lock.shield")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()

                    Button {
                        Task {
                            isTestingWebhook = true
                            if hasUnsavedWebhookChanges {
                                controller.saveCompletionWebhookConfig(webhookDraft)
                            }
                            await controller.testCompletionWebhook()
                            isTestingWebhook = false
                        }
                    } label: {
                        if isTestingWebhook {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("Testing…")
                            }
                        } else {
                            Label("Send Test Webhook", systemImage: "paperplane")
                        }
                    }
                    .disabled(isTestingWebhook || !webhookDraft.hasValidHTTPSURL)
                    .help(webhookDraft.hasValidHTTPSURL ? "Send a sample JSON test event to verify endpoint connectivity and auth" : "Enter a valid https:// (or localhost) URL first")

                    Button {
                        controller.saveCompletionWebhookConfig(webhookDraft)
                    } label: {
                        Label("Save Settings", systemImage: "checkmark.circle")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!hasUnsavedWebhookChanges)
                }
            }
            .padding(8)
        }
    }

    private func webhookStatusIcon(for message: String) -> String {
        let lower = message.lowercased()
        if lower.contains("failed") || lower.contains("error") || lower.contains("invalid") || lower.contains("rejected") {
            return "exclamationmark.triangle.fill"
        }
        if lower.contains("armed") || lower.contains("200") || lower.contains("201") || lower.contains("202") || lower.contains("204") || lower.contains("delivered") || lower.contains("succeeded") {
            return "checkmark.circle.fill"
        }
        return "info.circle.fill"
    }

    private func webhookStatusTone(for message: String) -> NoticeTone {
        let lower = message.lowercased()
        if lower.contains("failed") || lower.contains("error") || lower.contains("rejected") {
            return .error
        }
        if lower.contains("enter a valid") || lower.contains("invalid") {
            return .warning
        }
        if lower.contains("armed") || lower.contains("200") || lower.contains("201") || lower.contains("202") || lower.contains("204") || lower.contains("delivered") || lower.contains("succeeded") {
            return .success
        }
        return .info
    }

    private var cliReferenceCard: some View {
        let isSearching = !cliSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("macOS Recovery & Host Terminal Quick Reference")
                            .font(.headline)
                        Text("Boot any Intel Mac (2013–2020) into Recovery (⌘R), open Terminal, and run:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("Search CLI commands…", text: $cliSearchText)
                            .textFieldStyle(.plain)
                            .frame(width: 180)
                        if !cliSearchText.isEmpty {
                            Button { cliSearchText = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Clear CLI command search")
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
                }

                ForEach(cliGroups) { group in
                    let items = filteredItems(for: group)
                    if !items.isEmpty {
                        DisclosureGroup(
                            isExpanded: Binding(
                                get: { isSearching || expandedGroups.contains(group.id) },
                                set: { expanded in
                                    if expanded { expandedGroups.insert(group.id) } else { expandedGroups.remove(group.id) }
                                }
                            )
                        ) {
                            VStack(spacing: 6) {
                                ForEach(items) { item in
                                    commandRow(item: item)
                                }
                            }
                            .padding(.top, 6)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: group.icon)
                                    .foregroundStyle(Color.accentColor)
                                Text(group.id)
                                    .font(.subheadline.weight(.semibold))
                                Text("(\(items.count))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(8)
                        .background(Color.secondary.opacity(0.05))
                        .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
                    }
                }
            }
            .padding(6)
        }
    }

    private var aboutCard: some View {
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
                    Text("Standalone Intel Mac (x86_64) & Apple Silicon (M-Series) Deployment Workbench: Mixed-Model Parallel Target Disk Mode Restore with Native Intel apfs.efi Jumpstart Embedding, Automated Internet Recovery Rescue, Host↔Drive Two-Way Image Sync, Master Multi-Boot Bench Drive Builder, Parallel ASR Backup Capture, Apple Silicon DFU/VDM & Host Cache, Locked SSD Security Erase & Batch PDF QC Reporting Engine. Zero third-party dependencies.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
    }

    private func commandRow(item: CLICommandItem) -> some View {
        let isCopied = copiedCommandID == item.id
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.label)
                    .font(.caption.bold())
                Text(item.command)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Spacer()
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.command, forType: .string)
                copiedCommandID = item.id
                Task {
                    try? await Task.sleep(for: .seconds(1.6))
                    if copiedCommandID == item.id {
                        copiedCommandID = nil
                    }
                }
            } label: {
                if isCopied {
                    Label("Copied", systemImage: "checkmark")
                        .font(.caption2.bold())
                        .foregroundStyle(.green)
                } else {
                    Image(systemName: "doc.on.doc")
                }
            }
            .buttonStyle(.borderless)
            .help("Copy command")
            .accessibilityLabel(isCopied ? "Copied \(item.label)" : "Copy \(item.label) command")
        }
        .padding(8)
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}
