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

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(
                    controller.activeJob.title.isEmpty ? "Engine Output Console" : controller.activeJob.title,
                    systemImage: controller.activeJob.isRunning ? "gearshape.2.fill" : "terminal.fill"
                )
                .font(.headline)

                if controller.activeJob.isDryRun && (controller.activeJob.isRunning || !controller.consoleLines.isEmpty) {
                    Text("DRY-RUN")
                        .font(.caption2.bold())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.2))
                        .foregroundStyle(.orange)
                        .clipShape(Capsule())
                }

                Spacer()

                if controller.activeJob.isRunning {
                    Button("Cancel", role: .destructive) {
                        Task { await controller.cancelActiveJob() }
                    }
                    .controlSize(.small)
                }

                Button {
                    let fullText = controller.consoleLines.joined(separator: "\n")
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(fullText, forType: .string)
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                .controlSize(.small)
                .disabled(controller.consoleLines.isEmpty)

                Button("Clear") {
                    controller.consoleLines.removeAll()
                }
                .controlSize(.small)
                .disabled(controller.consoleLines.isEmpty || controller.activeJob.isRunning)
            }

            if controller.activeJob.isRunning || controller.activeJob.lastResultMessage != nil {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: controller.activeJob.progress)
                        .progressViewStyle(.linear)
                        .tint(controller.activeJob.didFail ? .red : .accentColor)

                    HStack {
                        Text(controller.activeJob.isRunning
                             ? controller.activeJob.currentStep
                             : (controller.activeJob.lastResultMessage ?? ""))
                            .font(.caption)
                            .foregroundStyle(controller.activeJob.didFail ? .red : .secondary)
                        Spacer()
                        Text("\(Int(controller.activeJob.progress * 100))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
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
                            ForEach(Array(controller.consoleLines.enumerated()), id: \.offset) { idx, line in
                                Text(line)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(lineColor(for: line))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(idx)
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
                .onChange(of: controller.consoleLines.count) { _, newCount in
                    if newCount > 0 {
                        proxy.scrollTo(newCount - 1, anchor: .bottom)
                    }
                }
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.35))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func lineColor(for line: String) -> Color {
        if line.contains("[ERROR]") || line.contains("FAILED") { return .red }
        if line.contains("[WARN]") { return .orange }
        if line.contains("[DONE]") || line.contains("✅") { return .green }
        if line.hasPrefix("===") { return .accentColor }
        return .primary
    }
}
