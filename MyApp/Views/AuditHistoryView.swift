//
//  AuditHistoryView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import SwiftUI

struct AuditHistoryView: View {
    @Bindable var controller: AppController
    @State private var searchText = ""
    @State private var statusFilter: AuditStatusFilter = .all
    @State private var modeFilter: AuditModeFilter = .all
    @State private var dateFilter: AuditDateFilter = .allTime

    private var stats: AuditSummaryStats {
        AuditAndSyncService.computeSummaryStats(entries: controller.auditEntries)
    }

    private var filteredEntries: [AuditLogEntry] {
        AuditAndSyncService.filterEntries(
            controller.auditEntries,
            searchText: searchText,
            statusFilter: statusFilter,
            modeFilter: modeFilter,
            dateFilter: dateFilter
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            kpiStrip
                .padding([.horizontal, .top], 20)

            HStack(spacing: 8) {
                TextField("Filter by serial, model, image, mode, or notes…", text: $searchText)
                    .textFieldStyle(.roundedBorder)

                Picker("Mode", selection: $modeFilter) {
                    ForEach(AuditModeFilter.allCases) { f in
                        Text(f.rawValue).tag(f)
                    }
                }
                .labelsHidden()
                .frame(width: 142)

                Picker("Status", selection: $statusFilter) {
                    ForEach(AuditStatusFilter.allCases) { f in
                        Text(f.rawValue).tag(f)
                    }
                }
                .labelsHidden()
                .frame(width: 96)

                Picker("Date", selection: $dateFilter) {
                    ForEach(AuditDateFilter.allCases) { f in
                        Text(f.rawValue).tag(f)
                    }
                }
                .labelsHidden()
                .frame(width: 118)
            }
            .padding(.horizontal, 20)

            if filteredEntries.isEmpty {
                ContentUnavailableView(
                    controller.auditEntries.isEmpty ? "No Audit Logs Yet" : "No Matching Audit Records",
                    systemImage: "list.bullet.clipboard",
                    description: Text(
                        controller.auditEntries.isEmpty
                            ? "Restore and Backup QC records logged by Target Disk Mode, Recovery Mode, or ASR Backup will appear here from \(controller.activeDrivePath)/logs/restore_history.csv."
                            : "Try clearing the search text or mode/status/date filters."
                    )
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filteredEntries) { entry in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 8) {
                            Image(systemName: entry.isSuccess ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(entry.isSuccess ? .green : .red)
                            Text("\(entry.modelID) — \(entry.modelName)")
                                .font(.subheadline.bold())
                            Text(entry.mode.uppercased())
                                .font(.caption2.bold())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(modeTint(for: entry.mode).opacity(0.16))
                                .foregroundStyle(modeTint(for: entry.mode))
                                .clipShape(Capsule())
                            Spacer()
                            Text(entry.timestamp)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Button {
                                controller.exportQCPDF(for: entry)
                            } label: {
                                Label("PDF QC", systemImage: "doc.richtext")
                            }
                            .controlSize(.small)
                            .help("Export printable 1-page PDF Quality Control Certificate")
                        }

                        HStack(spacing: 14) {
                            Text("Serial: \(entry.serial)")
                            Text("Image: \(entry.image)")
                            Text("Duration: \(entry.formattedDuration)")
                            Text("SMART: \(entry.smart)")
                            Text("Battery: \(entry.batteryCycles)")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)

                        if !entry.notes.isEmpty {
                            Text("Notes: \(entry.notes)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle("Audit & QC History")
        .toolbar {
            ToolbarItemGroup {
                Button {
                    controller.exportAuditCSV(entries: filteredEntries)
                } label: {
                    Label("Export CSV (\(filteredEntries.count))", systemImage: "square.and.arrow.up")
                }
                .disabled(filteredEntries.isEmpty)

                Button {
                    controller.exportBatchQCPDFs(entries: filteredEntries)
                } label: {
                    Label("Batch PDFs (\(filteredEntries.count))", systemImage: "doc.on.doc")
                }
                .disabled(filteredEntries.isEmpty)
                .help("Export individual printable 1-page PDF QC Certificates for all matching records into a folder.")

                Button {
                    Task { await controller.refreshAuditLogs() }
                } label: {
                    Label("Reload", systemImage: "arrow.clockwise")
                }
            }
        }
    }

    private func modeTint(for mode: String) -> Color {
        let lower = mode.lowercased()
        if lower.contains("tdm") { return .blue }
        if lower.contains("t2") || lower.contains("bridgeos") { return .orange }
        if lower.contains("m_series") || lower.contains("apple_silicon") || lower.contains("dfu") { return .indigo }
        if lower.contains("recovery") { return .purple }
        if lower.contains("backup") { return .teal }
        return .accentColor
    }

    private var kpiStrip: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 12)], spacing: 12) {
            kpiTile(
                title: "Total Operations",
                value: "\(stats.totalCount)",
                subtitle: "\(filteredEntries.count) matching filter",
                icon: "checkmark.seal.fill",
                tint: .blue
            )
            kpiTile(
                title: "Completed Today",
                value: "\(stats.todayCount)",
                subtitle: "Today's throughput",
                icon: "calendar",
                tint: .purple
            )
            kpiTile(
                title: "QC Pass Rate",
                value: stats.totalCount > 0 ? String(format: "%.1f%%", stats.passRatePercent) : "—",
                subtitle: "\(stats.successCount) passed / \(stats.totalCount - stats.successCount) failed",
                icon: "chart.line.uptrend.xyaxis",
                tint: stats.passRatePercent >= 90 || stats.totalCount == 0 ? .green : .orange
            )
            kpiTile(
                title: "Avg Duration",
                value: stats.totalCount > 0 ? stats.formattedAverageDuration : "—",
                subtitle: "Per Intel Mac operation",
                icon: "timer",
                tint: .teal
            )
        }
    }

    private func kpiTile(title: String, value: String, subtitle: String, icon: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Image(systemName: icon)
                    .foregroundStyle(tint)
                Spacer()
                Text(value)
                    .font(.title3.bold().monospacedDigit())
            }
            Text(title)
                .font(.caption.bold())
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(10)
        .background(.quaternary.opacity(0.35))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}
