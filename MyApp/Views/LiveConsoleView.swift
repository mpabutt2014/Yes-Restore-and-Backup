//
//  LiveConsoleView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import AppKit
import SwiftUI

struct LiveConsoleView: View {
    @Bindable var controller: AppController
    var collapsibleWhenIdle: Bool = false
    var showProgressHero: Bool = true
    var externalExpandTrigger: Int = 0

    @State private var isExpanded: Bool = true
    @State private var showingSavedLogsSheet = false
    @State private var pendingCancelJobID: UUID? = nil
    @State private var pendingCancelJobTitle: String = ""

    private var selectedJob: ParallelJobState? {
        guard let id = controller.selectedJobID else { return controller.jobs.last }
        return controller.jobs.first { $0.id == id } ?? controller.jobs.last
    }

    private var consoleAccent: Color {
        guard let cat = selectedJob?.category else { return .blue }
        switch cat {
        case .tdmRestore: return .blue
        case .backup: return .teal
        case .download: return .indigo
        case .maintenance: return .orange
        }
    }

    private var shouldCollapseToBar: Bool {
        collapsibleWhenIdle && !isExpanded && !controller.activeJob.isRunning
    }

    var body: some View {
        Group {
            if shouldCollapseToBar {
                collapsedConsoleBar
            } else {
                expandedConsoleBox
            }
        }
        .sheet(isPresented: $showingSavedLogsSheet) {
            SavedJobLogsSheet(controller: controller)
        }
        .alert(
            "Cancel Running Operation?",
            isPresented: Binding(
                get: { pendingCancelJobID != nil },
                set: { if !$0 { pendingCancelJobID = nil } }
            ),
            presenting: pendingCancelJobID
        ) { capturedID in
            Button("Keep Running", role: .cancel) {
                pendingCancelJobID = nil
            }
            Button("Cancel Job", role: .destructive) {
                pendingCancelJobID = nil
                Task { await controller.cancelJob(id: capturedID) }
            }
        } message: { capturedID in
            let resolvedTitle = controller.jobs.first(where: { $0.id == capturedID })?.title ?? pendingCancelJobTitle
            let jobTitle = resolvedTitle.isEmpty ? "the active job" : "\"\(resolvedTitle)\""
            Text("Aborting \(jobTitle) mid-operation may leave a target Mac disk or image incomplete. Are you sure you want to stop it?")
        }
        .onAppear {
            if collapsibleWhenIdle && !controller.activeJob.isRunning && controller.consoleLines.isEmpty {
                isExpanded = false
            }
        }
        .onChange(of: controller.activeJob.isRunning) { _, running in
            if running {
                isExpanded = true
            }
        }
        .onChange(of: externalExpandTrigger) { _, _ in
            isExpanded = true
        }
    }

    private var collapsedConsoleBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "terminal.fill")
                .foregroundStyle(.secondary)
            Text("Live Engine Console")
                .font(.subheadline.weight(.semibold))
            if controller.consoleLines.isEmpty {
                Text("Idle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                StatusPill(text: "\(controller.consoleLines.count) lines", tint: consoleAccent)
            }
            Spacer()
            Button {
                Task { await controller.refreshSavedJobLogs() }
                showingSavedLogsSheet = true
            } label: {
                Label("Saved Logs (\(controller.savedJobLogs.count))", systemImage: "clock.arrow.circlepath")
            }
            .controlSize(.small)

            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    isExpanded = true
                }
            } label: {
                Label("Show Console", systemImage: "chevron.down")
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.quaternary.opacity(0.32))
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous)
                .stroke(Color.secondary.opacity(0.16), lineWidth: 1)
        )
    }

    private var expandedConsoleBox: some View {
        VStack(alignment: .leading, spacing: 10) {
            if collapsibleWhenIdle && !controller.activeJob.isRunning {
                HStack {
                    Spacer()
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            isExpanded = false
                        }
                    } label: {
                        Label("Hide Console", systemImage: "chevron.up")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                }
                .padding(.bottom, -6)
            }

            if controller.jobs.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(controller.jobs.reversed()) { job in
                            let selected = controller.selectedJobID == job.id
                            let pct = Int((max(0, min(1, job.progress)) * 100.0).rounded())
                            Button {
                                controller.selectJob(job.id)
                            } label: {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(job.isRunning ? consoleAccent : (job.didFail ? Color.red : Color.green))
                                        .frame(width: 7, height: 7)
                                    Text(job.title)
                                        .font(.caption.weight(selected ? .semibold : .regular))
                                        .lineLimit(1)
                                    Text("\(pct)%")
                                        .font(.caption2.monospacedDigit().bold())
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(selected ? consoleAccent.opacity(0.18) : Color.secondary.opacity(0.09))
                                .overlay(
                                    Capsule()
                                        .stroke(selected ? consoleAccent.opacity(0.45) : Color.clear, lineWidth: 1)
                                )
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            let isCancelling = controller.selectedJobID.map { controller.cancellingJobIDs.contains($0) } ?? false

            ConsoleTerminalView(
                title: controller.activeJob.title.isEmpty ? "Engine Output Console" : controller.activeJob.title,
                lines: controller.consoleLines,
                emptyPlaceholder: "Ready. Output from the unified macdeploy engine will stream here live.",
                isRunning: controller.activeJob.isRunning,
                isDryRun: controller.activeJob.isDryRun,
                didFail: controller.activeJob.didFail,
                progress: controller.activeJob.progress,
                currentStep: controller.activeJob.currentStep,
                resultMessage: controller.activeJob.lastResultMessage,
                startedAt: controller.activeJob.startedAt,
                completedAt: controller.activeJob.completedAt,
                accentColor: consoleAccent,
                showAwakeBadge: controller.isPreventingSleep,
                showProgressHero: showProgressHero,
                savedLogsCount: controller.savedJobLogs.count,
                onOpenSavedLogs: {
                    Task { await controller.refreshSavedJobLogs() }
                    showingSavedLogsSheet = true
                },
                onCancel: controller.activeJob.isRunning ? {
                    let capturedID = selectedJob?.id ?? controller.selectedJobID ?? controller.activeJob.id
                    let capturedTitle = selectedJob?.title ?? controller.activeJob.title
                    pendingCancelJobTitle = capturedTitle
                    pendingCancelJobID = capturedID
                } : nil,
                isCancelling: isCancelling,
                onClear: {
                    controller.clearSelectedConsole()
                }
            )
        }
        .padding(12)
        .background(.quaternary.opacity(0.32))
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous)
                .stroke(Color.secondary.opacity(0.16), lineWidth: 1)
        )
    }
}

struct SavedJobLogsSheet: View {
    @Bindable var controller: AppController
    @Environment(\.dismiss) private var dismiss

    @AppStorage("YesRestoreBackup.ConsoleFontSize") private var storedFontSize: Double = ConsoleFormatting.defaultFontSize
    @AppStorage("YesRestoreBackup.ConsoleDarkTheme") private var useDarkTerminal: Bool = true

    @State private var selectedLogID: String?
    @State private var logContent: String = "Select a saved job log from the list to inspect its full output."
    @State private var fileSearchQuery: String = ""
    @State private var searchQuery: String = ""
    @State private var logFilter: ConsoleLogFilter = .all
    @State private var copiedConfirmation: Bool = false

    private var fontSize: Double {
        ConsoleFormatting.clampedFontSize(storedFontSize)
    }

    private var filteredLogFiles: [SavedJobLogFile] {
        let q = fileSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return controller.savedJobLogs }
        return controller.savedJobLogs.filter { $0.fileName.localizedCaseInsensitiveContains(q) }
    }

    private var selectedLog: SavedJobLogFile? {
        controller.savedJobLogs.first { $0.id == selectedLogID }
    }

    private var filteredLogLines: [String] {
        let all = logContent.components(separatedBy: .newlines)
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard logFilter != .all || !q.isEmpty else { return all }
        return all.filter { ConsoleFormatting.matches(line: $0, filter: logFilter, searchText: q) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Saved Job Logs (Intel & Apple Silicon)")
                        .font(.title3.bold())
                    Text("Every Intel restore, backup, USB flash, T2/M-Series DFU run, IPSW download, and OOBE run is archived automatically.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    controller.openSavedJobLogsFolder()
                } label: {
                    Label("Open Folder", systemImage: "folder")
                }
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            Divider()

            if controller.savedJobLogs.isEmpty {
                ContentUnavailableView(
                    "No Saved Job Logs Yet",
                    systemImage: "doc.text",
                    description: Text("Completed Intel and Apple Silicon jobs are automatically archived to \(controller.activeDrivePath)/logs/jobs.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    VStack(spacing: 6) {
                        TextField("Filter log files…", text: $fileSearchQuery)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .padding(.horizontal, 4)

                        List(filteredLogFiles, selection: $selectedLogID) { item in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.fileName)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                HStack {
                                    Text(item.modifiedDate.formatted(date: .abbreviated, time: .shortened))
                                    Spacer()
                                    Text(item.formattedSize)
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 3)
                            .tag(item.id)
                        }
                    }
                    .frame(minWidth: 250, maxWidth: 310)

                    VStack(alignment: .leading, spacing: 8) {
                        // Row 1: Title & File Actions
                        HStack(spacing: 8) {
                            Text(selectedLog?.fileName ?? "Preview")
                                .font(.subheadline.bold())
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            if let log = selectedLog {
                                Button {
                                    NSWorkspace.shared.activateFileViewerSelecting([log.fileURL])
                                } label: {
                                    Label("Reveal", systemImage: "folder")
                                }
                                .controlSize(.small)
                                .help("Reveal log file in Finder")
                            }
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(logContent, forType: .string)
                                copiedConfirmation = true
                                Task {
                                    try? await Task.sleep(for: .seconds(1.5))
                                    copiedConfirmation = false
                                }
                            } label: {
                                Label(copiedConfirmation ? "Copied!" : "Copy Log", systemImage: copiedConfirmation ? "checkmark" : "doc.on.doc")
                            }
                            .controlSize(.small)
                            .disabled(selectedLog == nil)
                        }

                        // Row 2: Filter, Search & Display Controls
                        HStack(spacing: 8) {
                            Picker("Filter", selection: $logFilter) {
                                ForEach(ConsoleLogFilter.allCases) { f in
                                    Text(f.rawValue).tag(f)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .controlSize(.small)
                            .frame(maxWidth: 235)

                            TextField("Search inside log…", text: $searchQuery)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                                .frame(minWidth: 120, maxWidth: 190)

                            Spacer()

                            HStack(spacing: 3) {
                                Button("A−") {
                                    storedFontSize = ConsoleFormatting.clampedFontSize(fontSize - 1)
                                }
                                .controlSize(.small)
                                .disabled(fontSize <= ConsoleFormatting.minFontSize)
                                .help("Decrease font size")
                                .accessibilityLabel("Decrease log font size")

                                Text("\(Int(fontSize)) pt")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)

                                Button("A+") {
                                    storedFontSize = ConsoleFormatting.clampedFontSize(fontSize + 1)
                                }
                                .controlSize(.small)
                                .disabled(fontSize >= ConsoleFormatting.maxFontSize)
                                .help("Increase font size")
                                .accessibilityLabel("Increase log font size")
                            }

                            Button {
                                useDarkTerminal.toggle()
                            } label: {
                                Image(systemName: useDarkTerminal ? "moon.fill" : "sun.max.fill")
                            }
                            .controlSize(.small)
                            .help(useDarkTerminal ? "Switch to System terminal theme" : "Switch to Dark high-contrast theme")
                            .accessibilityLabel(useDarkTerminal ? "Switch to Light terminal theme" : "Switch to Dark terminal theme")
                        }

                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 3) {
                                if filteredLogLines.isEmpty {
                                    Text("No lines match the current filter/search.")
                                        .font(.system(size: fontSize, design: .monospaced))
                                        .foregroundStyle(useDarkTerminal ? Color.white.opacity(0.55) : .secondary)
                                        .padding(10)
                                } else {
                                    ForEach(Array(filteredLogLines.enumerated()), id: \.offset) { _, line in
                                        Text(line.isEmpty ? " " : line)
                                            .font(.system(size: fontSize, weight: ConsoleFormatting.lineWeight(for: line), design: .monospaced))
                                            .foregroundStyle(ConsoleFormatting.lineColor(for: line, darkTheme: useDarkTerminal))
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                            }
                            .padding(12)
                        }
                        .background(useDarkTerminal ? TerminalTheme.darkBackground : TerminalTheme.lightBackground)
                        .clipShape(RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                        )
                    }
                    .padding(.leading, 8)
                }
            }
        }
        .padding(18)
        .frame(minWidth: 900, minHeight: 580)
        .task {
            await controller.refreshSavedJobLogs()
            if selectedLogID == nil, let first = controller.savedJobLogs.first {
                selectedLogID = first.id
            }
        }
        .task(id: selectedLogID) {
            guard let id = selectedLogID,
                  let log = controller.savedJobLogs.first(where: { $0.id == id }) else {
                logContent = "Select a saved job log from the list to inspect its full output."
                return
            }
            logContent = "Loading log…"
            let loaded = await controller.readSavedJobLog(log)
            if !Task.isCancelled {
                logContent = loaded
            }
        }
    }
}
