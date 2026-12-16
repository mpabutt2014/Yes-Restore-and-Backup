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
    @State private var showingSavedLogsSheet = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label(
                    controller.activeJob.title.isEmpty ? "Engine Output Console" : controller.activeJob.title,
                    systemImage: controller.activeJob.isRunning ? "gearshape.2.fill" : "terminal.fill"
                )
                .font(.headline)
                .lineLimit(1)

                if controller.activeJob.isDryRun && (controller.activeJob.isRunning || !controller.consoleLines.isEmpty) {
                    Text("DRY-RUN")
                        .font(.caption2.bold())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.2))
                        .foregroundStyle(.orange)
                        .clipShape(Capsule())
                }

                if controller.isPreventingSleep {
                    Label("Awake", systemImage: "bolt.shield.fill")
                        .font(.caption2.bold())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.18))
                        .foregroundStyle(.green)
                        .clipShape(Capsule())
                        .help("Host Mac sleep is automatically prevented via IOKit while jobs are running.")
                }

                Spacer()

                if controller.activeJob.isRunning {
                    let isCancelling = controller.selectedJobID.map { controller.cancellingJobIDs.contains($0) } ?? false
                    Button(isCancelling ? "Cancelling…" : "Cancel", role: .destructive) {
                        Task { await controller.cancelActiveJob() }
                    }
                    .controlSize(.small)
                    .disabled(isCancelling)
                }

                Button {
                    Task { await controller.refreshSavedJobLogs() }
                    showingSavedLogsSheet = true
                } label: {
                    Label("Saved Logs (\(controller.savedJobLogs.count))", systemImage: "clock.arrow.circlepath")
                }
                .controlSize(.small)

                Button {
                    let fullText = controller.consoleLines.map(\.text).joined(separator: "\n")
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(fullText, forType: .string)
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                .controlSize(.small)
                .disabled(controller.consoleLines.isEmpty)

                Button("Clear") {
                    controller.clearSelectedConsole()
                }
                .controlSize(.small)
                .disabled(controller.consoleLines.isEmpty || controller.activeJob.isRunning)
            }

            if controller.jobs.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(controller.jobs.reversed()) { job in
                            let selected = controller.selectedJobID == job.id
                            Button {
                                controller.selectJob(job.id)
                            } label: {
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(job.isRunning ? Color.blue : (job.didFail ? Color.red : Color.green))
                                        .frame(width: 7, height: 7)
                                    Text(job.title)
                                        .font(.caption.weight(selected ? .semibold : .regular))
                                        .lineLimit(1)
                                    Text("\(Int(job.progress * 100))%")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(selected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.1))
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            if controller.activeJob.isRunning || controller.activeJob.lastResultMessage != nil {
                TimelineView(.periodic(from: .now, by: controller.activeJob.isRunning ? 1 : 60)) { context in
                    VStack(alignment: .leading, spacing: 4) {
                        ProgressView(value: controller.activeJob.progress)
                            .progressViewStyle(.linear)
                            .tint(controller.activeJob.didFail ? .red : .accentColor)

                        HStack(spacing: 8) {
                            Text(controller.activeJob.isRunning
                                 ? controller.activeJob.currentStep
                                 : (controller.activeJob.lastResultMessage ?? ""))
                                .font(.caption)
                                .foregroundStyle(controller.activeJob.didFail ? .red : .secondary)
                                .lineLimit(1)
                            Spacer()
                            if controller.activeJob.startedAt != nil {
                                Text("Elapsed: \(controller.activeJob.formattedElapsed(now: context.date))")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            if let eta = controller.activeJob.formattedETA(now: context.date) {
                                Text("• \(eta)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.blue)
                            }
                            Text("\(Int(controller.activeJob.progress * 100))%")
                                .font(.caption.bold().monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        if controller.consoleLines.isEmpty {
                            Text("Ready. Output from the unified macdeploy engine will stream here live.")
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .padding(8)
                        } else {
                            ForEach(controller.consoleLines) { line in
                                Text(line.text)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(lineColor(for: line.text))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(line.id)
                            }
                        }
                    }
                    .padding(8)
                }
                .frame(minHeight: 150, maxHeight: 220)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                )
                .onChange(of: controller.consoleLines.last?.id) { _, lastID in
                    if let lastID {
                        proxy.scrollTo(lastID, anchor: .bottom)
                    }
                }
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.35))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .sheet(isPresented: $showingSavedLogsSheet) {
            SavedJobLogsSheet(controller: controller)
        }
    }

    private func lineColor(for line: String) -> Color {
        if line.contains("[ERROR]") || line.contains("FAILED") { return .red }
        if line.contains("[WARN]") { return .orange }
        if line.contains("[DONE]") || line.contains("✅") { return .green }
        if line.hasPrefix("===") { return .accentColor }
        return .primary
    }
}

private struct SavedJobLogsSheet: View {
    @Bindable var controller: AppController
    @Environment(\.dismiss) private var dismiss

    @State private var selectedLogID: String?
    @State private var logContent: String = "Select a saved job log from the list to inspect its full output."

    private var selectedLog: SavedJobLogFile? {
        controller.savedJobLogs.first { $0.id == selectedLogID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Saved Job Logs")
                        .font(.title3.bold())
                    Text("Every restore, backup, download, USB flash, and diagnostic run is automatically archived.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    controller.openSavedJobLogsFolder()
                } label: {
                    Label("Open Logs Folder", systemImage: "folder")
                }
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }

            Divider()

            if controller.savedJobLogs.isEmpty {
                ContentUnavailableView(
                    "No Saved Job Logs Yet",
                    systemImage: "doc.text",
                    description: Text("Completed jobs are automatically archived to \(controller.activeDrivePath)/logs/jobs.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    List(controller.savedJobLogs, selection: $selectedLogID) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.fileName)
                                .font(.caption.bold())
                                .lineLimit(1)
                            HStack {
                                Text(item.modifiedDate.formatted(date: .abbreviated, time: .shortened))
                                Spacer()
                                Text(item.formattedSize)
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                        .tag(item.id)
                    }
                    .frame(minWidth: 230, maxWidth: 280)

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(selectedLog?.fileName ?? "Preview")
                                .font(.caption.bold())
                            Spacer()
                            if let log = selectedLog {
                                Button("Reveal in Finder") {
                                    NSWorkspace.shared.activateFileViewerSelecting([log.fileURL])
                                }
                                .controlSize(.small)
                            }
                            Button("Copy Log") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(logContent, forType: .string)
                            }
                            .controlSize(.small)
                            .disabled(selectedLog == nil)
                        }
                        ScrollView {
                            Text(logContent)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                        }
                        .background(Color(nsColor: .textBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .padding(.leading, 8)
                }
            }
        }
        .padding(18)
        .frame(minWidth: 740, minHeight: 460)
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
