//
//  AuditHistoryView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import SwiftUI

private struct ParsedHardwareQC {
    let smart: String?
    let battery: String?
    let lock: String?
    let remainingNotes: String

    var hasAnyTag: Bool {
        smart != nil || battery != nil || lock != nil
    }

    static func isMeaningful(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.lowercased()
        return lower != "n/a" && lower != "na" && lower != "unknown" && lower != "-" && lower != "—" && lower != "none"
    }

    static func parse(from entry: AuditLogEntry) -> ParsedHardwareQC {
        var smart: String? = nil
        var battery: String? = nil
        var lock: String? = nil
        var keptNotes: [String] = []

        let segments = entry.notesWithoutOperator.components(separatedBy: "|")
        for rawSegment in segments {
            let trimmed = rawSegment.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let lower = trimmed.lowercased()
            let isQCSegment = lower.hasPrefix("qc:")
                || lower.contains("smart:")
                || lower.contains("battery:")
                || lower.contains("lock:")

            if isQCSegment {
                let body: String
                if lower.hasPrefix("qc:") {
                    body = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    body = trimmed
                }

                var leftoverParts: [String] = []
                for rawPart in body.components(separatedBy: "•") {
                    let part = rawPart.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !part.isEmpty else { continue }
                    let partLower = part.lowercased()
                    if partLower.hasPrefix("smart:") {
                        let val = String(part.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
                        if isMeaningful(val) { smart = val }
                    } else if partLower.hasPrefix("battery:") {
                        let val = String(part.dropFirst(8)).trimmingCharacters(in: .whitespacesAndNewlines)
                        if isMeaningful(val) { battery = val }
                    } else if partLower.hasPrefix("lock:") {
                        let val = String(part.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
                        if isMeaningful(val) { lock = val }
                    } else {
                        leftoverParts.append(part)
                    }
                }
                if !leftoverParts.isEmpty {
                    keptNotes.append(leftoverParts.joined(separator: " • "))
                }
            } else {
                keptNotes.append(trimmed)
            }
        }

        if smart == nil, isMeaningful(entry.smart) {
            smart = entry.smart.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if battery == nil, isMeaningful(entry.batteryCycles) {
            let trimmed = entry.batteryCycles.trimmingCharacters(in: .whitespacesAndNewlines)
            battery = Int(trimmed) != nil ? "\(trimmed) cyc" : trimmed
        }

        return ParsedHardwareQC(
            smart: smart,
            battery: battery,
            lock: lock,
            remainingNotes: keptNotes.joined(separator: " | ")
        )
    }

    static func enrichedEntryForPDF(_ entry: AuditLogEntry) -> AuditLogEntry {
        let qc = parse(from: entry)
        let resolvedSmart = isMeaningful(entry.smart) ? entry.smart : (qc.smart ?? entry.smart)
        let resolvedBattery = isMeaningful(entry.batteryCycles) ? entry.batteryCycles : (qc.battery ?? entry.batteryCycles)
        if resolvedSmart == entry.smart && resolvedBattery == entry.batteryCycles {
            return entry
        }
        return AuditLogEntry(
            id: entry.id,
            timestamp: entry.timestamp,
            mode: entry.mode,
            serial: entry.serial,
            modelID: entry.modelID,
            modelName: entry.modelName,
            cpu: entry.cpu,
            ramGB: entry.ramGB,
            ssd: entry.ssd,
            smart: resolvedSmart,
            batteryCycles: resolvedBattery,
            image: entry.image,
            osLabel: entry.osLabel,
            durationSeconds: entry.durationSeconds,
            status: entry.status,
            notes: entry.notes
        )
    }
}

struct AuditHistoryView: View {
    @Bindable var controller: AppController

    private var searchTextBinding: Binding<String> {
        Binding(
            get: { controller.auditFilterDraft.searchText },
            set: { controller.auditFilterDraft.searchText = $0 }
        )
    }

    private var statusFilter: AuditStatusFilter {
        AuditStatusFilter(rawValue: controller.auditFilterDraft.selectedStatus) ?? .all
    }

    private var statusFilterBinding: Binding<AuditStatusFilter> {
        Binding(
            get: { AuditStatusFilter(rawValue: controller.auditFilterDraft.selectedStatus) ?? .all },
            set: { controller.auditFilterDraft.selectedStatus = $0.rawValue }
        )
    }

    private var modeFilter: AuditModeFilter {
        AuditModeFilter(rawValue: controller.auditFilterDraft.selectedCategory) ?? .all
    }

    private var modeFilterBinding: Binding<AuditModeFilter> {
        Binding(
            get: { AuditModeFilter(rawValue: controller.auditFilterDraft.selectedCategory) ?? .all },
            set: { controller.auditFilterDraft.selectedCategory = $0.rawValue }
        )
    }

    private var dateFilter: AuditDateFilter {
        AuditDateFilter(rawValue: controller.auditFilterDraft.selectedDateRange) ?? .allTime
    }

    private var dateFilterBinding: Binding<AuditDateFilter> {
        Binding(
            get: { AuditDateFilter(rawValue: controller.auditFilterDraft.selectedDateRange) ?? .allTime },
            set: { controller.auditFilterDraft.selectedDateRange = $0.rawValue }
        )
    }

    private var selectedOperatorTag: String {
        let raw = controller.auditFilterDraft.selectedOperator
        return raw.isEmpty ? "All" : raw
    }

    private var operatorFilterBinding: Binding<String> {
        Binding(
            get: { selectedOperatorTag },
            set: { controller.auditFilterDraft.selectedOperator = $0 }
        )
    }

    private var effectiveOperatorFilter: String {
        selectedOperatorTag == "All" ? "" : selectedOperatorTag
    }

    private var availableOperators: [String] {
        AuditAndSyncService.distinctOperators(entries: controller.auditEntries)
    }

    private func computeFilteredEntries() -> [AuditLogEntry] {
        AuditAndSyncService.filterEntries(
            controller.auditEntries,
            searchText: controller.auditFilterDraft.searchText,
            statusFilter: statusFilter,
            modeFilter: modeFilter,
            dateFilter: dateFilter,
            operatorFilter: effectiveOperatorFilter
        )
    }

    private var hasActiveFilters: Bool {
        !controller.auditFilterDraft.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || statusFilter != .all
            || modeFilter != .all
            || dateFilter != .allTime
            || !effectiveOperatorFilter.isEmpty
    }

    private func resetFilters() {
        controller.auditFilterDraft.searchText = ""
        controller.auditFilterDraft.selectedStatus = AuditStatusFilter.all.rawValue
        controller.auditFilterDraft.selectedCategory = "All"
        controller.auditFilterDraft.selectedDateRange = AuditDateFilter.allTime.rawValue
        controller.auditFilterDraft.selectedOperator = "All"
    }

    private func consumePendingBarcodeIfNeeded() {
        if let scanned = controller.consumePendingBarcode(for: .auditHistory), !scanned.isEmpty {
            controller.auditFilterDraft.searchText = scanned
        }
    }

    var body: some View {
        let filtered = computeFilteredEntries()
        let stats = AuditAndSyncService.computeSummaryStats(entries: controller.auditEntries)
        let operatorStats = AuditAndSyncService.computeOperatorStats(entries: controller.auditEntries)

        return VStack(alignment: .leading, spacing: 14) {
            kpiStrip(stats: stats, matchingCount: filtered.count)
                .padding([.horizontal, .top], 20)

            if !operatorStats.isEmpty {
                technicianThroughputStrip(operatorStats: operatorStats)
                    .padding(.horizontal, 20)
            }

            filterBar
                .padding(.horizontal, 20)

            if filtered.isEmpty {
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
                List(filtered) { entry in
                    auditRow(for: entry)
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle("Audit & QC History")
        .onAppear {
            consumePendingBarcodeIfNeeded()
        }
        .onChange(of: controller.pendingBarcodeDispatch) { _, _ in
            consumePendingBarcodeIfNeeded()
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
                    controller.exportAuditCSV(entries: filtered)
                } label: {
                    Label("Export CSV (\(filtered.count))", systemImage: "square.and.arrow.up")
                }
                .disabled(filtered.isEmpty)

                Button {
                    let enriched = filtered.map { ParsedHardwareQC.enrichedEntryForPDF($0) }
                    controller.exportBatchQCPDFs(entries: enriched)
                } label: {
                    Label("Batch PDFs (\(filtered.count))", systemImage: "doc.on.doc")
                }
                .disabled(filtered.isEmpty)
                .help("Export individual printable 1-page PDF QC Certificates for all matching records into a folder.")

                Button {
                    Task { await controller.refreshAuditLogs() }
                } label: {
                    Label("Reload", systemImage: "arrow.clockwise")
                }
            }
        }
    }

    private var filterPickers: some View {
        HStack(spacing: 8) {
            Picker("Mode", selection: modeFilterBinding) {
                ForEach(AuditModeFilter.allCases) { f in
                    Text("Mode: \(f.rawValue)").tag(f)
                }
            }
            .labelsHidden()
            .accessibilityLabel("Filter by mode")
            .frame(minWidth: 120, maxWidth: 145)

            Picker("Technician", selection: operatorFilterBinding) {
                Text("All Technicians").tag("All")
                ForEach(availableOperators, id: \.self) { op in
                    Text("@\(op)").tag(op)
                }
                if controller.auditEntries.contains(where: { $0.parsedOperator == nil }) {
                    Text("Unattributed").tag("Unattributed")
                }
            }
            .labelsHidden()
            .accessibilityLabel("Filter by technician")
            .frame(minWidth: 118, maxWidth: 138)

            Picker("Status", selection: statusFilterBinding) {
                ForEach(AuditStatusFilter.allCases) { f in
                    Text("Status: \(f.rawValue)").tag(f)
                }
            }
            .labelsHidden()
            .accessibilityLabel("Filter by status")
            .frame(minWidth: 105, maxWidth: 118)

            Picker("Date", selection: dateFilterBinding) {
                ForEach(AuditDateFilter.allCases) { f in
                    Text(f.rawValue).tag(f)
                }
            }
            .labelsHidden()
            .accessibilityLabel("Filter by date range")
            .frame(minWidth: 98, maxWidth: 112)
        }
    }

    private var filterBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                TextField("Filter by serial, model, image, mode, or notes…", text: searchTextBinding)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 200)
                filterPickers
                if hasActiveFilters {
                    Button("Reset") { resetFilters() }
                        .controlSize(.small)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    TextField("Filter by serial, model, image, mode, or notes…", text: searchTextBinding)
                        .textFieldStyle(.roundedBorder)
                    if hasActiveFilters {
                        Button("Reset") { resetFilters() }
                            .controlSize(.small)
                    }
                }
                filterPickers
            }
        }
    }

    private func auditRowTitleBlock(for entry: AuditLogEntry) -> some View {
        HStack(spacing: 8) {
            Image(systemName: entry.isSuccess ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(entry.isSuccess ? .green : .red)
            Text("\(entry.modelID) — \(entry.modelName)")
                .font(.subheadline.bold())
                .lineLimit(1)
                .truncationMode(.tail)
            StatusPill(text: entry.mode.uppercased(), color: modeTint(for: entry.mode))
            if let op = entry.parsedOperator {
                StatusPill(text: "@\(op)", color: .teal)
            }
        }
    }

    private func auditRowActionsBlock(for entry: AuditLogEntry) -> some View {
        HStack(spacing: 8) {
            Text(entry.timestamp)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)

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
                controller.exportQCPDF(for: ParsedHardwareQC.enrichedEntryForPDF(entry))
            } label: {
                Label("PDF QC", systemImage: "doc.richtext")
            }
            .controlSize(.small)
            .help("Export printable 1-page PDF Quality Control Certificate")
        }
    }

    private func auditRow(for entry: AuditLogEntry) -> some View {
        let qc = ParsedHardwareQC.parse(from: entry)

        return VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    auditRowTitleBlock(for: entry)
                    Spacer(minLength: 8)
                    auditRowActionsBlock(for: entry)
                }

                VStack(alignment: .leading, spacing: 6) {
                    auditRowTitleBlock(for: entry)
                    HStack {
                        Spacer(minLength: 0)
                        auditRowActionsBlock(for: entry)
                    }
                }
            }

            Text("Serial: \(entry.serial)  •  Image: \(entry.image)  •  Duration: \(entry.formattedDuration)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)

            if qc.hasAnyTag {
                qcPillsStrip(qc: qc)
            }

            if !qc.remainingNotes.isEmpty {
                Text("Notes: \(qc.remainingNotes)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 4)
    }

    private func qcPillsStrip(qc: ParsedHardwareQC) -> some View {
        HStack(spacing: 6) {
            if let smart = qc.smart {
                StatusPill(
                    text: "SMART: \(smart)",
                    color: smartTint(for: smart),
                    icon: "internaldrive"
                )
            }
            if let battery = qc.battery {
                StatusPill(
                    text: "Battery: \(battery)",
                    color: batteryTint(for: battery),
                    icon: "battery.100"
                )
            }
            if let lock = qc.lock {
                StatusPill(
                    text: "Lock: \(lock)",
                    color: lockTint(for: lock),
                    icon: "lock.shield"
                )
            }
            Spacer(minLength: 0)
        }
    }

    private func smartTint(for smart: String) -> Color {
        let lower = smart.lowercased()
        if lower.contains("verified") || lower.contains("pass") || lower.contains("ok") || lower.contains("healthy") {
            return .green
        }
        if lower.contains("fail") || lower.contains("error") || lower.contains("bad") {
            return .red
        }
        return .orange
    }

    private func batteryTint(for battery: String) -> Color {
        if let pctMatch = battery.split(separator: "%").first,
           let digits = pctMatch.split(whereSeparator: { !$0.isNumber }).last,
           let pct = Int(digits) {
            if pct >= 80 { return .green }
            if pct >= 60 { return .orange }
            return .red
        }
        return .teal
    }

    private func lockTint(for lock: String) -> Color {
        let lower = lock.lowercased()
        if lower.contains("clean") || lower.contains("off") || lower.contains("disabled") || lower.contains("unlocked") || lower.contains("clear") {
            return .green
        }
        if lower.contains("locked") || lower.contains("enabled") || lower.contains("active") || lower.contains("mdm") || lower.contains("dep") || lower.contains("fmi") {
            return .red
        }
        return .orange
    }

    private func technicianThroughputStrip(operatorStats: [AuditOperatorStats]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Label("Technicians:", systemImage: "person.2.fill")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)

                ForEach(operatorStats) { stat in
                    let isSelected = effectiveOperatorFilter == stat.operatorName
                    Button {
                        controller.auditFilterDraft.selectedOperator = isSelected ? "All" : stat.operatorName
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

    private func kpiStrip(stats: AuditSummaryStats, matchingCount: Int) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 12)], spacing: 12) {
            kpiTile(
                title: "Total Operations",
                value: "\(stats.totalCount)",
                subtitle: "\(matchingCount) matching filter",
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
