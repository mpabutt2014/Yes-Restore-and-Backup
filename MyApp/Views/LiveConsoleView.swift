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
            if controller.jobs.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(controller.jobs.reversed()) { job in
                            let selected = controller.selectedJobID == job.id
                            Button {
                                controller.selectJob(job.id)
                            } label: {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(job.isRunning ? Color.blue : (job.didFail ? Color.red : Color.green))
                                        .frame(width: 8, height: 8)
                                    Text(job.title)
                                        .font(.subheadline.weight(selected ? .semibold : .regular))
                                        .lineLimit(1)
                                    Text("\(Int(job.progress * 100))%")
                                        .font(.caption.monospacedDigit().bold())
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(selected ? Color.accentColor.opacity(0.20) : Color.secondary.opacity(0.10))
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
                accentColor: .blue,
                showAwakeBadge: controller.isPreventingSleep,
                savedLogsCount: controller.savedJobLogs.count,
                onOpenSavedLogs: {
                    Task { await controller.refreshSavedJobLogs() }
                    showingSavedLogsSheet = true
                },
                onCancel: controller.activeJob.isRunning ? {
                    Task { await controller.cancelActiveJob() }
                } : nil,
                isCancelling: isCancelling,
                onClear: {
                    controller.clearSelectedConsole()
                }
            )
        }
        .padding(12)
        .background(.quaternary.opacity(0.35))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .sheet(isPresented: $showingSavedLogsSheet) {
            SavedJobLogsSheet(controller: controller)
        }
    }
}

struct SavedJobLogsSheet: View {
    @Bindable var controller: AppController
    @Environment(\.dismiss) private var dismiss

    @AppStorage("YesRestoreBackup.ConsoleFontSize") private var storedFontSize: Double = ConsoleFormatting.defaultFontSize
    @AppStorage("YesRestoreBackup.ConsoleDarkTheme") private var useDarkTerminal: Bool = true

    @State private var selectedLogID: String?
    @State private var logContent: String = "Select a saved job log from the list to inspect its full output."
    @State private var searchQuery: String = ""

    private var fontSize: Double {
        ConsoleFormatting.clampedFontSize(storedFontSize)
    }

    private var selectedLog: SavedJobLogFile? {
        controller.savedJobLogs.first { $0.id == selectedLogID }
    }

    private var filteredLogLines: [String] {
        let all = logContent.components(separatedBy: .newlines)
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return all }
        return all.filter { $0.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Saved Job Logs (Intel & Apple Silicon)")
                        .font(.title3.bold())
                    Text("Every Intel restore, backup, USB flash, Apple Silicon DFU restore/revive, IPSW download, and OOBE run is automatically archived.")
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
                    description: Text("Completed Intel and Apple Silicon jobs are automatically archived to \(controller.activeDrivePath)/logs/jobs.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    List(controller.savedJobLogs, selection: $selectedLogID) { item in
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
                    .frame(minWidth: 250, maxWidth: 310)

                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Text(selectedLog?.fileName ?? "Preview")
                                .font(.subheadline.bold())
                                .lineLimit(1)
                            Spacer()

                            HStack(spacing: 3) {
                                Button("A−") {
                                    storedFontSize = ConsoleFormatting.clampedFontSize(fontSize - 1)
                                }
                                .controlSize(.small)
                                .disabled(fontSize <= ConsoleFormatting.minFontSize)

                                Text("\(Int(fontSize)) pt")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)

                                Button("A+") {
                                    storedFontSize = ConsoleFormatting.clampedFontSize(fontSize + 1)
                                }
                                .controlSize(.small)
                                .disabled(fontSize >= ConsoleFormatting.maxFontSize)
                            }

                            TextField("Search log…", text: $searchQuery)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                                .frame(width: 140)

                            Button {
                                useDarkTerminal.toggle()
                            } label: {
                                Image(systemName: useDarkTerminal ? "moon.fill" : "sun.max.fill")
                            }
                            .controlSize(.small)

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
                            Text(filteredLogLines.joined(separator: "\n"))
                                .font(.system(size: fontSize, design: .monospaced))
                                .foregroundStyle(useDarkTerminal ? Color(red: 0.91, green: 0.93, blue: 0.96) : .primary)
                                .lineSpacing(3)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                        }
                        .background(useDarkTerminal ? Color(red: 0.067, green: 0.078, blue: 0.094) : Color(nsColor: .textBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                        )
                    }
                    .padding(.leading, 8)
                }
            }
        }
        .padding(18)
        .frame(minWidth: 880, minHeight: 560)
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
