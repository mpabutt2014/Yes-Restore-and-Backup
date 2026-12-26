//
//  SettingsAndCLIView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import AppKit
import SwiftUI

private struct DetectedBenchPort: Identifiable, Equatable {
    var id: String { locationID }
    let locationID: String
    let deviceHints: [String]
}

private struct BenchPortRowEditor: View {
    let portKey: String
    let currentLabel: String
    let onSave: (String) -> Void
    let onDelete: () -> Void

    @State private var draftLabel: String = ""

    private var hasUnsavedChange: Bool {
        draftLabel.trimmingCharacters(in: .whitespacesAndNewlines) != currentLabel
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(portKey)
                .font(.system(.caption, design: .monospaced).weight(.semibold))
                .foregroundStyle(.primary)
                .frame(width: 140, alignment: .leading)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)

            TextField("Port Label (e.g. Port 1 — Left USB-C)", text: $draftLabel)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    let trimmed = draftLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        onSave(trimmed)
                    }
                }

            if hasUnsavedChange {
                Button("Save") {
                    onSave(draftLabel.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                .disabled(draftLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            Button(role: .destructive) {
                onDelete()
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Remove port label for \(portKey)")
            .accessibilityLabel("Remove port label for \(portKey)")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
        .onAppear {
            draftLabel = currentLabel
        }
        .onChange(of: currentLabel) { _, updated in
            draftLabel = updated
        }
    }
}

private struct DetectedBenchPortRow: View {
    let port: DetectedBenchPort
    let existingLabel: String
    let onSave: (String) -> Void

    @State private var draftLabel: String = ""

    private var trimmedDraft: String {
        draftLabel.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(port.locationID)
                        .font(.system(.caption, design: .monospaced).bold())
                        .textSelection(.enabled)
                    if !existingLabel.isEmpty {
                        StatusPill(text: existingLabel, color: .green, icon: "tag.fill")
                    }
                }
                if !port.deviceHints.isEmpty {
                    Text("Connected: \(port.deviceHints.prefix(3).joined(separator: " • "))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(minWidth: 180, alignment: .leading)

            TextField("e.g. Port 1 — Left USB-C", text: $draftLabel)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    if !trimmedDraft.isEmpty {
                        onSave(trimmedDraft)
                    }
                }

            Button(existingLabel.isEmpty ? "Assign" : "Update") {
                onSave(trimmedDraft)
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
            .disabled(trimmedDraft.isEmpty || trimmedDraft == existingLabel)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.accentColor.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
        .onAppear {
            draftLabel = existingLabel
        }
        .onChange(of: existingLabel) { _, updated in
            draftLabel = updated
        }
    }
}

struct SettingsAndCLIView: View {
    @Bindable var controller: AppController
    @State private var cliSearchText: String = ""
    @State private var copiedCommandID: String?
    @State private var expandedGroups: Set<String> = ["Restore & Boot Repair"]
    @State private var webhookDraft: CompletionWebhookConfig = .default
    @State private var isTestingWebhook: Bool = false
    @State private var availablePrinters: [String] = []
    @State private var showOutboxPreview: Bool = false
    @State private var showClearOutboxConfirm: Bool = false

    // F3 Physical Bench Port Labels state
    @State private var newPortKey: String = ""
    @State private var newPortLabel: String = ""
    @State private var isDetectingPorts: Bool = false
    @State private var detectedPorts: [DetectedBenchPort] = []
    @State private var portDetectionMessage: String? = nil

    private var hasUnsavedWebhookChanges: Bool {
        var normalizedDraft = webhookDraft
        normalizedDraft.endpointURL = webhookDraft.endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        normalizedDraft.authBearerToken = webhookDraft.authBearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        normalizedDraft.preferredThermalPrinterName = webhookDraft.preferredThermalPrinterName.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalizedDraft != controller.completionWebhookConfig
    }

    private var preferredThermalPrinterBinding: Binding<String> {
        Binding(
            get: { webhookDraft.preferredThermalPrinterName },
            set: { newPrinter in
                webhookDraft.preferredThermalPrinterName = newPrinter
                var persisted = controller.completionWebhookConfig
                persisted.preferredThermalPrinterName = newPrinter
                controller.saveCompletionWebhookConfig(persisted)
            }
        )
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
                if controller.auth.canConfigureSettings {
                    completionWebhookCard
                    benchPortLabelsCard
                }
                cliReferenceCard
                aboutCard
            }
            .padding(20)
        }
        .navigationTitle("Settings & CLI Reference")
        .onAppear {
            webhookDraft = controller.completionWebhookConfig
            availablePrinters = QCLabelGenerator.availablePrinterNames()
        }
        .onChange(of: controller.completionWebhookConfig) { oldVal, updated in
            if webhookDraft == oldVal {
                webhookDraft = updated
            } else {
                webhookDraft.preferredThermalPrinterName = updated.preferredThermalPrinterName
            }
        }
        .alert("Clear Offline Webhook Outbox?", isPresented: $showClearOutboxConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Clear \(controller.pendingWebhookOutbox.count) Queued Item(s)", role: .destructive) {
                controller.clearWebhookOutbox()
            }
        } message: {
            Text("Permanently discard all \(controller.pendingWebhookOutbox.count) pending failed webhook delivery record(s)? Discarded audit events cannot be retried.")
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
                    if controller.auth.canAccess(.permissions) {
                        Button(controller.isZeroPromptAccessActive ? "Manage…" : "Enable One-Time…") {
                            controller.selectedSection = .permissions
                        }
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
                    if controller.auth.isAdmin {
                        Toggle("Dry-Run Safe Simulation Mode (simulates destructive commands without altering disks)", isOn: $controller.dryRunMode)
                    } else {
                        Label(
                            "Dry-Run Safe Simulation Mode (Administrator-only setting)",
                            systemImage: "lock.shield"
                        )
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    }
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
        let selectedPrinter = webhookDraft.preferredThermalPrinterName.trimmingCharacters(in: .whitespacesAndNewlines)
        let pendingCount = controller.pendingWebhookOutbox.count

        return GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.up.right.square.fill")
                        .foregroundStyle(isArmed ? .green : .blue)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text("Completion Webhook / ERP / Google Sheets Sync & Thermal Labels")
                                .font(.headline)
                            StatusPill(
                                text: isArmed ? "ARMED" : (controller.completionWebhookConfig.isEnabled ? "URL REQUIRED" : "DISABLED"),
                                color: isArmed ? .green : (controller.completionWebhookConfig.isEnabled ? .orange : .secondary)
                            )
                            if pendingCount > 0 {
                                StatusPill(
                                    text: "\(pendingCount) QUEUED",
                                    color: .orange,
                                    icon: "tray.full.fill"
                                )
                            }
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

                HStack(alignment: .top, spacing: 8) {
                    Text("Payload & Printing:")
                        .frame(width: 160, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Include Hardware QC snapshot (SSD SMART, Battery health, Activation Lock)", isOn: $webhookDraft.includeHardwareQC)
                        Toggle("Auto-print 2.25\" × 1.25\" thermal QR QC sticker on successful restore", isOn: $webhookDraft.autoPrintQRStickerOnSuccess)
                    }
                    Spacer()
                }

                // F1: Silent Thermal Printer Picker
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("Thermal Printer:")
                            .frame(width: 160, alignment: .trailing)
                        Picker("Thermal Printer", selection: preferredThermalPrinterBinding) {
                            Text("None (Show Print Dialog)").tag("")
                            ForEach(availablePrinters, id: \.self) { printerName in
                                Text(printerName).tag(printerName)
                            }
                            if !selectedPrinter.isEmpty && !availablePrinters.contains(selectedPrinter) {
                                Text("\(selectedPrinter) (Not Connected)").tag(selectedPrinter)
                            }
                        }
                        .labelsHidden()
                        .accessibilityLabel("Preferred Thermal Label Printer")
                        .frame(maxWidth: 320)

                        Button {
                            availablePrinters = QCLabelGenerator.availablePrinterNames()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.borderless)
                        .help("Refresh installed macOS printers")
                        .accessibilityLabel("Refresh installed macOS printers")

                        if !selectedPrinter.isEmpty {
                            StatusPill(text: "Silent Auto-Print Ready", color: .green, icon: "printer.fill")
                        }
                        Spacer()
                    }

                    HStack(alignment: .top, spacing: 6) {
                        Text("")
                            .frame(width: 160, alignment: .trailing)
                        let needsPrinterWarning = webhookDraft.autoPrintQRStickerOnSuccess && selectedPrinter.isEmpty
                        Image(systemName: needsPrinterWarning ? "exclamationmark.triangle.fill" : "info.circle")
                            .font(.caption)
                            .foregroundStyle(needsPrinterWarning ? .orange : .secondary)
                        Text(
                            needsPrinterWarning
                                ? "Auto-Print QR prints silently ONLY when a thermal printer is selected above — with 'None' selected, auto-print is skipped to prevent modal print dialogs from interrupting the bench."
                                : "Auto-Print QR prints silently ONLY when a thermal printer is selected here (preventing modal print dialogs from interrupting the bench)."
                        )
                        .font(.caption)
                        .foregroundStyle(needsPrinterWarning ? .orange : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Divider()

                // F4: Resilient Offline Webhook Retry Outbox
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text("Offline Retry Outbox:")
                            .frame(width: 160, alignment: .trailing)
                        StatusPill(
                            text: pendingCount == 0
                                ? "0 Pending"
                                : "\(pendingCount) Pending Failed Deliver\(pendingCount == 1 ? "y" : "ies")",
                            color: pendingCount == 0 ? .green : .orange,
                            icon: pendingCount == 0 ? "checkmark.circle.fill" : "tray.full.fill"
                        )
                        Spacer()

                        Button {
                            Task { await controller.retryPendingWebhooks() }
                        } label: {
                            if controller.isRetryingWebhooks {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small)
                                    Text("Retrying…")
                                }
                            } else {
                                Label("Retry Pending (\(pendingCount))", systemImage: "arrow.clockwise")
                            }
                        }
                        .controlSize(.small)
                        .disabled(controller.isRetryingWebhooks || pendingCount == 0)
                        .help("Re-send all queued failed webhook deliveries from the offline outbox")

                        Button(role: .destructive) {
                            showClearOutboxConfirm = true
                        } label: {
                            Label("Clear Outbox", systemImage: "trash")
                        }
                        .controlSize(.small)
                        .disabled(controller.isRetryingWebhooks || pendingCount == 0)
                        .help("Permanently discard all pending failed webhook items")
                    }

                    if !controller.pendingWebhookOutbox.isEmpty {
                        HStack(alignment: .top, spacing: 8) {
                            Text("")
                                .frame(width: 160, alignment: .trailing)
                            DisclosureGroup(isExpanded: $showOutboxPreview) {
                                VStack(alignment: .leading, spacing: 6) {
                                    ForEach(Array(controller.pendingWebhookOutbox.suffix(10).reversed())) { item in
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 6) {
                                                Text(item.payload.serial.isEmpty ? "Unknown Serial" : item.payload.serial)
                                                    .font(.system(.caption, design: .monospaced).bold())
                                                Text("• \(item.payload.modelID)")
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                StatusPill(text: item.payload.action.uppercased(), color: .blue)
                                                Spacer()
                                                Text("Attempts: \(item.attemptCount)")
                                                    .font(.caption2.monospacedDigit())
                                                    .foregroundStyle(.secondary)
                                            }
                                            if !item.lastError.isEmpty {
                                                Text(item.lastError)
                                                    .font(.caption2)
                                                    .foregroundStyle(.orange)
                                                    .lineLimit(2)
                                            }
                                            Text(item.endpointURL)
                                                .font(.system(.caption2, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                        .padding(7)
                                        .background(Color(nsColor: .textBackgroundColor))
                                        .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
                                    }
                                    if controller.pendingWebhookOutbox.count > 10 {
                                        Text("Showing 10 most recent of \(controller.pendingWebhookOutbox.count) queued deliveries.")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.top, 6)
                            } label: {
                                Text("Preview Failed Webhook Deliveries (\(controller.pendingWebhookOutbox.count))")
                                    .font(.caption.weight(.semibold))
                            }
                            .padding(8)
                            .background(Color.orange.opacity(0.08))
                            .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
                        }
                    }
                }

                Divider()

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

    // MARK: - F3 Physical Bench Port / Cable Naming

    private var benchPortLabelsCard: some View {
        let sortedKeys = controller.benchPortLabels.keys.sorted()
        let trimmedNewKey = newPortKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNewLabel = newPortLabel.trimmingCharacters(in: .whitespacesAndNewlines)

        return GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "cable.connector")
                        .foregroundStyle(.blue)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text("Physical Bench Port & Cable Naming")
                                .font(.headline)
                            StatusPill(
                                text: "\(controller.benchPortLabels.count) Labeled",
                                color: controller.benchPortLabels.isEmpty ? .secondary : .blue
                            )
                        }
                        Text("Assign human-friendly bench cable names (e.g. \"Port 1 — Left USB-C\") to USB/Thunderbolt location IDs so technicians can instantly identify which physical cable is ready to unplug.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()

                    Button {
                        detectConnectedBenchPorts()
                    } label: {
                        if isDetectingPorts {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("Detecting…")
                            }
                        } else {
                            Label("Detect Connected Ports", systemImage: "antenna.radiowaves.left.and.right")
                        }
                    }
                    .disabled(isDetectingPorts)
                    .help("Scan connected USB/Thunderbolt hubs and target Macs for physical port location IDs")
                }

                if let msg = portDetectionMessage, !msg.isEmpty {
                    InlineNoticeBar(
                        icon: detectedPorts.isEmpty ? "info.circle.fill" : "checkmark.circle.fill",
                        message: msg,
                        tone: detectedPorts.isEmpty ? .info : .success
                    ) {
                        Button {
                            portDetectionMessage = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Dismiss port detection notice")
                    }
                }

                if !detectedPorts.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Detected Connected USB / Thunderbolt Ports (\(detectedPorts.count))")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        ForEach(detectedPorts) { port in
                            DetectedBenchPortRow(
                                port: port,
                                existingLabel: controller.benchPortLabels[port.locationID] ?? ""
                            ) { label in
                                controller.setBenchPortLabel(label, forPortKey: port.locationID)
                            }
                        }
                    }
                }

                Divider()

                // Manual Add Row
                HStack(spacing: 8) {
                    TextField("Location ID / Key (e.g. 0x01100000)", text: $newPortKey)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.callout, design: .monospaced))
                        .frame(maxWidth: 230)
                    TextField("Human Label (e.g. Port 1 — Left USB-C)", text: $newPortLabel)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            addManualBenchPortLabel()
                        }
                    Button {
                        addManualBenchPortLabel()
                    } label: {
                        Label("Add Label", systemImage: "plus.circle")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(trimmedNewKey.isEmpty || trimmedNewLabel.isEmpty)
                }

                // Saved Mappings List
                if sortedKeys.isEmpty {
                    Text("No bench port labels saved yet. Click \"Detect Connected Ports\" with cables plugged in or enter a USB location ID above.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 2)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Saved Bench Port Mappings (\(sortedKeys.count))")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        ForEach(sortedKeys, id: \.self) { key in
                            BenchPortRowEditor(
                                portKey: key,
                                currentLabel: controller.benchPortLabels[key] ?? "",
                                onSave: { updated in
                                    controller.setBenchPortLabel(updated, forPortKey: key)
                                },
                                onDelete: {
                                    controller.setBenchPortLabel("", forPortKey: key)
                                }
                            )
                        }
                    }
                }
            }
            .padding(8)
        }
    }

    private func addManualBenchPortLabel() {
        let key = newPortKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = newPortLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !label.isEmpty else { return }
        controller.setBenchPortLabel(label, forPortKey: key)
        newPortKey = ""
        newPortLabel = ""
    }

    private func detectConnectedBenchPorts() {
        guard !isDetectingPorts else { return }
        isDetectingPorts = true
        Task {
            let rawMap = await Task.detached(priority: .userInitiated) {
                AuditAndSyncService.detectConnectedPortLocationIDs()
            }.value
            controller.detectedPortLocationByDeviceKey = rawMap

            var grouped: [String: Set<String>] = [:]
            for (deviceKey, locID) in rawMap {
                let trimmedLoc = locID.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedLoc.isEmpty else { continue }
                grouped[trimmedLoc, default: []].insert(deviceKey)
            }
            for t2 in controller.intelT2DFU.devices where !t2.locationID.isEmpty {
                grouped[t2.locationID, default: []].insert("T2 ECID \(t2.ecid)")
            }
            for mDev in controller.appleSilicon.devices where !mDev.locationID.isEmpty {
                grouped[mDev.locationID, default: []].insert("M-Series ECID \(mDev.ecid)")
            }

            let sorted = grouped.keys.sorted().map { loc in
                DetectedBenchPort(
                    locationID: loc,
                    deviceHints: grouped[loc, default: []].sorted()
                )
            }
            detectedPorts = sorted
            portDetectionMessage = sorted.isEmpty
                ? "No external USB/Thunderbolt ports with active devices detected. Plug in a Mac or USB-C hub and click Detect again."
                : "Detected \(sorted.count) active USB/Thunderbolt port location(s). Name any cable below."
            isDetectingPorts = false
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
