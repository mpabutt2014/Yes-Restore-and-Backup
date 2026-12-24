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
    @State private var operatorFilter: String = ""

    private var stats: AuditSummaryStats {
        AuditAndSyncService.computeSummaryStats(entries: controller.auditEntries)
    }

    private var operatorStats: [AuditOperatorStats] {
        AuditAndSyncService.computeOperatorStats(entries: controller.auditEntries)
    }

    private var availableOperators: [String] {
        AuditAndSyncService.distinctOperators(entries: controller.auditEntries)
    }

    private var filteredEntries: [AuditLogEntry] {
        AuditAndSyncService.filterEntries(
            controller.auditEntries,
            searchText: searchText,
            statusFilter: statusFilter,
            modeFilter: modeFilter,
            dateFilter: dateFilter,
            operatorFilter: operatorFilter
        )
    }

    private var hasActiveFilters: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || statusFilter != .all
            || modeFilter != .all
            || dateFilter != .allTime
            || !operatorFilter.isEmpty
    }

    private func resetFilters() {
        searchText = ""
        statusFilter = .all
        modeFilter = .all
        dateFilter = .allTime
        operatorFilter = ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            kpiStrip
                .padding([.horizontal, .top], 20)

            if !operatorStats.isEmpty {
                technicianThroughputStrip
                    .padding(.horizontal, 20)
            }

            HStack(spacing: 8) {
                TextField("Filter by serial, model, image, mode, or notes…", text: $searchText)
                    .textFieldStyle(.roundedBorder)

                Picker("Mode", selection: $modeFilter) {
                    ForEach(AuditModeFilter.allCases) { f in
                        Text("Mode: \(f.rawValue)").tag(f)
                    }
                }
                .labelsHidden()
                .frame(width: 145)

                Picker("Technician", selection: $operatorFilter) {
                    Text("All Technicians").tag("")
                    ForEach(availableOperators, id: \.self) { op in
                        Text("@\(op)").tag(op)
                    }
                    if controller.auditEntries.contains(where: { $0.parsedOperator == nil }) {
                        Text("Unattributed").tag("Unattributed")
                    }
                }
                .labelsHidden()
                .frame(width: 138)

                Picker("Status", selection: $statusFilter) {
                    ForEach(AuditStatusFilter.allCases) { f in
                        Text("Status: \(f.rawValue)").tag(f)
                    }
                }
                .labelsHidden()
                .frame(width: 118)

                Picker("Date", selection: $dateFilter) {
                    ForEach(AuditDateFilter.allCases) { f in
                        Text(f.rawValue).tag(f)
                    }
                }
                .labelsHidden()
                .frame(width: 112)

                if hasActiveFilters {
                    Button("Reset") {
                        resetFilters()
                    }
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 20)

            if filteredEntries.isEmpty {
                ContentUnavailableView {
                    Label(
                        controller.auditEntries.isEmpty ? "No Audit Logs Yet" : "No Matching Audit Records",
                        systemImage: "list.bullet.clipboard"
                    )
                } description: {
                    Text(
                        controller.auditEntries.isEmpty
                            ? "Restore and Backup QC records logged by Target Disk Mode, Intel T2 DFU, Apple Silicon DFU, or ASR Backup will appear here from \(controller.activeDrivePath)/logs/restore_history.csv."
                            : "No audit records match your current search or filter settings."
                    )
                } actions: {
                    if hasActiveFilters {
                        Button("Reset Filters") { resetFilters() }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filteredEntries) { entry in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 8) {
                            Image(systemName: entry.isSuccess ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(entry.isSuccess ? .green : .red)
                            Text("\(entry.modelID) — \(entry.modelName)")
                                .font(.subheadline.bold())
                            StatusPill(text: entry.mode.uppercased(), color: modeTint(for: entry.mode))
                            if let op = entry.parsedOperator {
                                StatusPill(text: "@\(op)", color: .teal)
                            }
                            Spacer()
                            Text(entry.timestamp)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Menu {
                                Button {
                                    controller.printThermalQCLabel(for: entry)
                                } label: {
                                    Label("Print 2.25\" × 1.25\" QR Sticker…", systemImage: "printer")
                                }
                                Button {
                                    controller.exportThermalQCLabelPDF(for: entry)
                                } label: {
                                    Label("Save QR Sticker PDF…", systemImage: "qrcode")
                                }
                            } label: {
                                Label("QR Label", systemImage: "qrcode")
                            }
                            .controlSize(.small)
                            .help("Print or save a thermal 2.25\" × 1.25\" QC sticker with scannable QR code")

                            Button {
                                controller.exportQCPDF(for: entry)
                            } label: {
                                Label("PDF QC", systemImage: "doc.richtext")
                            }
                            .controlSize(.small)
                            .help("Export printable 1-page PDF Quality Control Certificate")
                        }

                        Text("Serial: \(entry.serial)  •  Image: \(entry.image)  •  Duration: \(entry.formattedDuration)  •  SMART: \(entry.smart)  •  Battery: \(entry.batteryCycles)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)

                        let cleanNotes = entry.notesWithoutOperator
                        if !cleanNotes.isEmpty {
                            Text("Notes: \(cleanNotes)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle("Audit & QC History")
        .onChange(of: controller.lastScannedBarcodeSerial) { _, scanned in
            if let scanned, !scanned.isEmpty, controller.selectedSection == .auditHistory {
                searchText = scanned
            }
        }
        .toolbar {
            ToolbarItemGroup {
                Button {
                    controller.isBarcodeScannerPresented = true
                } label: {
                    Label("Scan Serial", systemImage: "barcode.viewfinder")
                }
                .help("Scan a Mac serial barcode (⌘B) to jump straight to its QC record")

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

    private var technicianThroughputStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Label("Technicians:", systemImage: "person.2.fill")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)

                ForEach(operatorStats) { stat in
                    let isSelected = operatorFilter == stat.operatorName
                    Button {
                        operatorFilter = isSelected ? "" : stat.operatorName
                    } label: {
                        HStack(spacing: 5) {
                            Text(stat.operatorName == "Unattributed" ? "Unattributed" : "@\(stat.operatorName)")
                                .font(.caption.bold())
                            Text("• \(stat.todayCount) today / \(stat.totalCount) total")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Text(String(format: "%.0f%%", stat.passRatePercent))
                                .font(.caption2.bold().monospacedDigit())
                                .foregroundStyle(stat.passRatePercent >= 90 ? .green : .orange)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(isSelected ? Color.accentColor.opacity(0.20) : Color.primary.opacity(0.05))
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(isSelected ? Color.accentColor.opacity(0.6) : Color.clear, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .help("Click to filter audit history by \(stat.operatorName)")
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
        if lower.contains("add_user") { return .indigo }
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
                subtitle: "Per completed operation",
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
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))
    }
}
