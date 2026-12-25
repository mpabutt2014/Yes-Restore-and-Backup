//
//  AuditHistoryView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum AuditHistoryDisplayMode: String, CaseIterable, Identifiable {
    case allRecords = "All Audit Records"
    case twoStageTickets = "Two-Stage T2 → TDM Tickets"

    var id: String { rawValue }
}

private struct ParsedHardwareQC {
    let intakeGrade: HardwareGrade?
    let smart: String?
    let battery: String?
    let lock: String?
    let remainingNotes: String

    var hasAnyTag: Bool {
        intakeGrade != nil || smart != nil || battery != nil || lock != nil
    }

    static func isMeaningful(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.lowercased()
        return lower != "n/a" && lower != "na" && lower != "unknown" && lower != "-" && lower != "—" && lower != "none"
    }

    static func parseIntakeGrade(from token: String) -> HardwareGrade? {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()

        // Strip leading `Intake=` / `Intake:` / `Grade=` / `Grade:` prefix for exact checks
        var value = lower
        for prefix in ["intake=", "intake:", "cosmetic=", "cosmetic:", "cosmetic grade:", "cosmetic grade="] {
            if value.hasPrefix(prefix) {
                value = String(value.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }

        if value == "grade a" || value == "a" || lower.contains("grade a") || lower.contains("intake=a") {
            return .gradeA
        }
        if value == "grade b" || value == "b" || lower.contains("grade b") || lower.contains("intake=b") {
            return .gradeB
        }
        if value == "grade c" || value == "c" || lower.contains("grade c") || lower.contains("intake=c") {
            return .gradeC
        }
        return nil
    }

    private static func isPureGradeToken(_ token: String) -> Bool {
        let lower = token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower == "grade a"
            || lower == "grade b"
            || lower == "grade c"
            || lower == "intake=grade a"
            || lower == "intake=grade b"
            || lower == "intake=grade c"
            || lower == "intake=a"
            || lower == "intake=b"
            || lower == "intake=c"
            || lower == "intake: grade a"
            || lower == "intake: grade b"
            || lower == "intake: grade c"
    }

    static func parse(from entry: AuditLogEntry) -> ParsedHardwareQC {
        var intakeGrade: HardwareGrade? = nil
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
                    } else if partLower.hasPrefix("actlock:") {
                        let val = String(part.dropFirst(8)).trimmingCharacters(in: .whitespacesAndNewlines)
                        if lock == nil, isMeaningful(val) {
                            lock = val
                        } else if isMeaningful(val) {
                            leftoverParts.append(part)
                        }
                    } else if let parsedGrade = parseIntakeGrade(from: part) {
                        if intakeGrade == nil { intakeGrade = parsedGrade }
                        if !isPureGradeToken(part) {
                            leftoverParts.append(part)
                        }
                    } else {
                        leftoverParts.append(part)
                    }
                }
                if !leftoverParts.isEmpty {
                    keptNotes.append(leftoverParts.joined(separator: " • "))
                }
            } else {
                if intakeGrade == nil, let parsedGrade = parseIntakeGrade(from: trimmed) {
                    intakeGrade = parsedGrade
                }
                if !isPureGradeToken(trimmed) {
                    keptNotes.append(trimmed)
                }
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
            intakeGrade: intakeGrade,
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
    @State private var displayMode: AuditHistoryDisplayMode = .allRecords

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

    private func computeFilteredTickets(_ allTickets: [TwoStageRefurbTicket]) -> [TwoStageRefurbTicket] {
        let q = controller.auditFilterDraft.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let opFilter = effectiveOperatorFilter
        return allTickets.filter { ticket in
            if !opFilter.isEmpty {
                let t2Op = ticket.t2Entry?.parsedOperator ?? ""
                let tdmOp = ticket.tdmEntry?.parsedOperator ?? ""
                let matchesOp = t2Op.caseInsensitiveCompare(opFilter) == .orderedSame
                    || tdmOp.caseInsensitiveCompare(opFilter) == .orderedSame
                if !matchesOp { return false }
            }
            guard !q.isEmpty else { return true }
            return ticket.serial.localizedCaseInsensitiveContains(q)
                || ticket.ecid.localizedCaseInsensitiveContains(q)
                || ticket.modelName.localizedCaseInsensitiveContains(q)
                || ticket.stageSummary.localizedCaseInsensitiveContains(q)
                || (ticket.t2Entry?.notes.localizedCaseInsensitiveContains(q) ?? false)
                || (ticket.tdmEntry?.notes.localizedCaseInsensitiveContains(q) ?? false)
                || (ticket.t2Entry?.modelID.localizedCaseInsensitiveContains(q) ?? false)
                || (ticket.tdmEntry?.modelID.localizedCaseInsensitiveContains(q) ?? false)
        }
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
        let allTickets = controller.twoStageRefurbTickets
        let filteredTickets = computeFilteredTickets(allTickets)

        return VStack(alignment: .leading, spacing: 14) {
            if !controller.pendingWebhookOutbox.isEmpty {
                pendingWebhookOutboxHeaderBanner
                    .padding([.horizontal, .top], 20)
            }

            kpiStrip(stats: stats, matchingCount: filtered.count, ticketCount: allTickets.count)
                .padding(.horizontal, 20)
                .padding(.top, controller.pendingWebhookOutbox.isEmpty ? 20 : 0)

            if !operatorStats.isEmpty {
                technicianThroughputStrip(operatorStats: operatorStats)
                    .padding(.horizontal, 20)
            }

            viewModeHeaderBar(auditCount: filtered.count, ticketCount: filteredTickets.count, totalTickets: allTickets.count)
                .padding(.horizontal, 20)

            filterBar
                .padding(.horizontal, 20)

            switch displayMode {
            case .allRecords:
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

            case .twoStageTickets:
                if filteredTickets.isEmpty {
                    ContentUnavailableView {
                        Label(
                            allTickets.isEmpty ? "No Two-Stage T2 → TDM Tickets Yet" : "No Matching Two-Stage Tickets",
                            systemImage: "arrow.triangle.2.circlepath.doc.on.clipboard"
                        )
                    } description: {
                        Text(
                            allTickets.isEmpty
                                ? "When an Intel T2 Mac completes Stage 1 (BridgeOS DFU) and Stage 2 (Intel TDM macOS Restore) — or has a paired ECID↔Serial — its unified refurbishment ticket appears here with 1-click Combined QC PDF export."
                                : "No two-stage refurbishment tickets match your current search or technician filter."
                        )
                    } actions: {
                        if hasActiveFilters {
                            Button("Reset Filters") { resetFilters() }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(filteredTickets) { ticket in
                        twoStageTicketRow(for: ticket)
                    }
                    .listStyle(.inset)
                }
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
                if !controller.pendingWebhookOutbox.isEmpty {
                    let count = controller.pendingWebhookOutbox.count
                    Button {
                        Task { await controller.retryPendingWebhooks() }
                    } label: {
                        Label(
                            controller.isRetryingWebhooks
                                ? "Retrying Webhooks…"
                                : "Retry \(count) Webhook\(count == 1 ? "" : "s")",
                            systemImage: "exclamationmark.arrow.circlepath"
                        )
                    }
                    .tint(.orange)
                    .disabled(controller.isRetryingWebhooks)
                    .help("Retry \(count) failed completion webhook delivery item(s) queued offline")
                }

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

    // MARK: - F4 Pending Webhook Outbox Header Banner

    private var pendingWebhookOutboxHeaderBanner: some View {
        let count = controller.pendingWebhookOutbox.count
        return InlineNoticeBar(
            icon: "tray.full.fill",
            message: "\(count) completion webhook deliver\(count == 1 ? "y" : "ies") failed while offline and \(count == 1 ? "is" : "are") queued in the retry outbox.",
            tone: .warning
        ) {
            HStack(spacing: 8) {
                StatusPill(
                    text: "\(count) Pending",
                    color: .orange,
                    icon: "paperplane.circle"
                )
                Button {
                    Task { await controller.retryPendingWebhooks() }
                } label: {
                    if controller.isRetryingWebhooks {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.small)
                            Text("Retrying…")
                        }
                    } else {
                        Label("Retry \(count) Webhook\(count == 1 ? "" : "s")", systemImage: "arrow.clockwise")
                    }
                }
                .buttonStyle(BenchPrimaryButtonStyle(tint: .orange, compact: true))
                .disabled(controller.isRetryingWebhooks)
            }
        }
    }

    // MARK: - F2 View Mode Switcher (All Logs vs Two-Stage T2 → TDM Tickets)

    private func viewModeHeaderBar(auditCount: Int, ticketCount: Int, totalTickets: Int) -> some View {
        HStack(spacing: 10) {
            Picker("Audit View Mode", selection: $displayMode) {
                Text("All Audit Records (\(auditCount))").tag(AuditHistoryDisplayMode.allRecords)
                Text("Two-Stage T2 → TDM Tickets (\(ticketCount))").tag(AuditHistoryDisplayMode.twoStageTickets)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(maxWidth: 460)

            if totalTickets > 0 {
                let completedCount = controller.twoStageRefurbTickets.filter(\.isFullyCompleted).count
                StatusPill(
                    text: "\(completedCount)/\(totalTickets) Fully Refurbished",
                    color: completedCount == totalTickets ? .green : .blue,
                    icon: "checkmark.seal"
                )
            }
            Spacer()
        }
    }

    // MARK: - F2 Two-Stage T2 → TDM Ticket Row & Export

    private func twoStageTicketRow(for ticket: TwoStageRefurbTicket) -> some View {
        let primaryOperator = ticket.tdmEntry?.parsedOperator ?? ticket.t2Entry?.parsedOperator
        let modelID = [ticket.tdmEntry?.modelID, ticket.t2Entry?.modelID]
            .compactMap { $0 }
            .first(where: { !$0.isEmpty && $0 != "Unknown" })
        let hasFailure = (ticket.t2Entry?.isSuccess == false) || (ticket.tdmEntry?.isSuccess == false)
        let overallTint: Color = ticket.isFullyCompleted ? .green : (hasFailure ? .red : .orange)
        let overallIcon: String = ticket.isFullyCompleted
            ? "checkmark.seal.fill"
            : (hasFailure ? "xmark.octagon.fill" : "clock.arrow.circlepath")

        let parsedGrade: HardwareGrade? = {
            if let tdm = ticket.tdmEntry, let g = ParsedHardwareQC.parse(from: tdm).intakeGrade {
                return g
            }
            if let t2 = ticket.t2Entry, let g = ParsedHardwareQC.parse(from: t2).intakeGrade {
                return g
            }
            return nil
        }()

        return VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    ticketHeaderLeft(
                        ticket: ticket,
                        modelID: modelID,
                        overallIcon: overallIcon,
                        overallTint: overallTint,
                        primaryOperator: primaryOperator,
                        parsedGrade: parsedGrade
                    )
                    Spacer(minLength: 8)
                    Button {
                        exportCombinedTwoStagePDF(for: ticket)
                    } label: {
                        Label("Export Combined QC PDF", systemImage: "doc.richtext.fill")
                    }
                    .buttonStyle(BenchSecondaryButtonStyle(tint: .blue, compact: true))
                    .help("Export a unified 1-page PDF QC Certificate combining Stage 1 (T2 BridgeOS DFU) and Stage 2 (Intel TDM macOS Restore)")
                }

                VStack(alignment: .leading, spacing: 6) {
                    ticketHeaderLeft(
                        ticket: ticket,
                        modelID: modelID,
                        overallIcon: overallIcon,
                        overallTint: overallTint,
                        primaryOperator: primaryOperator,
                        parsedGrade: parsedGrade
                    )
                    HStack {
                        Spacer(minLength: 0)
                        Button {
                            exportCombinedTwoStagePDF(for: ticket)
                        } label: {
                            Label("Export Combined QC PDF", systemImage: "doc.richtext.fill")
                        }
                        .buttonStyle(BenchSecondaryButtonStyle(tint: .blue, compact: true))
                    }
                }
            }

            HStack(spacing: 12) {
                Label(
                    "Serial: \(ticket.serial.isEmpty ? "Unpaired" : ticket.serial)",
                    systemImage: "barcode"
                )
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)

                Label(
                    "ECID: \(ticket.ecid.isEmpty ? "—" : ticket.ecid)",
                    systemImage: "cpu"
                )
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)

                Spacer(minLength: 0)
            }

            HStack(alignment: .top, spacing: 10) {
                stageBadgeCard(
                    stageTitle: "Stage 1 — Intel T2 BridgeOS DFU",
                    entry: ticket.t2Entry,
                    accent: .orange
                )
                stageBadgeCard(
                    stageTitle: "Stage 2 — Intel TDM macOS Restore",
                    entry: ticket.tdmEntry,
                    accent: .blue
                )
            }
        }
        .padding(.vertical, 6)
    }

    private func ticketHeaderLeft(
        ticket: TwoStageRefurbTicket,
        modelID: String?,
        overallIcon: String,
        overallTint: Color,
        primaryOperator: String?,
        parsedGrade: HardwareGrade?
    ) -> some View {
        FlowLayout(spacing: 6, lineSpacing: 4) {
            Image(systemName: overallIcon)
                .foregroundStyle(overallTint)
            Text(modelID.map { "\($0) — \(ticket.modelName)" } ?? ticket.modelName)
                .font(.subheadline.bold())
                .lineLimit(1)
            StatusPill(text: ticket.stageSummary, color: overallTint)
            if let grade = parsedGrade, grade != .ungraded {
                StatusPill(
                    text: grade.rawValue,
                    color: gradeTint(for: grade),
                    icon: gradeIcon(for: grade)
                )
            }
            if let op = primaryOperator {
                StatusPill(text: "@\(op)", color: .teal)
            }
        }
    }

    private func stageBadgeCard(stageTitle: String, entry: AuditLogEntry?, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Image(systemName: entry == nil ? "circle.dashed" : (entry?.isSuccess == true ? "checkmark.circle.fill" : "xmark.circle.fill"))
                    .font(.caption)
                    .foregroundStyle(entry == nil ? Color.secondary : (entry?.isSuccess == true ? Color.green : Color.red))
                Text(stageTitle)
                    .font(.caption.bold())
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let entry {
                    StatusPill(
                        text: entry.status.uppercased(),
                        color: entry.isSuccess ? .green : .red
                    )
                } else {
                    StatusPill(text: "PENDING", color: .secondary)
                }
            }

            if let entry {
                Text("\(entry.timestamp) • \(entry.formattedDuration)\(entry.parsedOperator.map { " • @\($0)" } ?? "")")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                let detail = [entry.osLabel, entry.image].filter { !$0.isEmpty }.joined(separator: " • ")
                if !detail.isEmpty {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            } else {
                Text("Not recorded yet")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accent.opacity(0.06))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous)
                .stroke(accent.opacity(0.22), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
    }

    private func matchingIntakeScorecard(for ticket: TwoStageRefurbTicket) -> HardwareIntakeScorecard? {
        let normSerial = SerialBarcodeNormalizer.normalize(ticket.serial)
        guard !normSerial.isEmpty else { return nil }
        if let disk = controller.connectedDisks.first(where: {
            guard let sn = $0.detectedSerialHint else { return false }
            return SerialBarcodeNormalizer.normalize(sn) == normSerial
        }) {
            return controller.tdmDraft.perDiskIntakeScorecards[disk.id]
        }
        return nil
    }

    private func exportCombinedTwoStagePDF(for ticket: TwoStageRefurbTicket) {
        let primaryID = !ticket.serial.isEmpty ? ticket.serial : ticket.ecid
        let safeID = AppController.sanitizeFileName(primaryID, fallback: "T2_Mac")
        let safeModel = AppController.sanitizeFileName(ticket.modelName, fallback: "Refurb")
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "TwoStage_QC_\(safeID)_\(safeModel).pdf"
        panel.allowedContentTypes = [.pdf]
        guard panel.runModal() == .OK, let dest = panel.url else { return }

        let scorecard = matchingIntakeScorecard(for: ticket)
        if QCPDFReportGenerator.exportTwoStageTicketCertificate(
            ticket: ticket,
            intakeScorecard: scorecard,
            to: dest
        ) {
            controller.statusBanner = "Saved Combined Two-Stage QC Certificate to \(dest.lastPathComponent)."
            NSWorkspace.shared.activateFileViewerSelecting([dest])
        } else {
            controller.statusBanner = "Failed to export Combined Two-Stage QC Certificate."
        }
    }

    private var filterPickers: some View {
        HStack(spacing: 8) {
            if displayMode == .allRecords {
                Picker("Mode", selection: modeFilterBinding) {
                    ForEach(AuditModeFilter.allCases) { f in
                        Text("Mode: \(f.rawValue)").tag(f)
                    }
                }
                .labelsHidden()
                .accessibilityLabel("Filter by mode")
                .frame(minWidth: 120, maxWidth: 145)
            }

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

            if displayMode == .allRecords {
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
    }

    private var filterBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                TextField(
                    displayMode == .twoStageTickets
                        ? "Filter two-stage tickets by serial, ECID, model, or notes…"
                        : "Filter by serial, model, image, mode, or notes…",
                    text: searchTextBinding
                )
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
                    TextField(
                        displayMode == .twoStageTickets
                            ? "Filter two-stage tickets by serial, ECID, model, or notes…"
                            : "Filter by serial, model, image, mode, or notes…",
                        text: searchTextBinding
                    )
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

    private func auditRowTitleBlock(for entry: AuditLogEntry, intakeGrade: HardwareGrade?) -> some View {
        HStack(spacing: 8) {
            Image(systemName: entry.isSuccess ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(entry.isSuccess ? .green : .red)
            Text("\(entry.modelID) — \(entry.modelName)")
                .font(.subheadline.bold())
                .lineLimit(1)
                .truncationMode(.tail)
            StatusPill(text: entry.mode.uppercased(), color: modeTint(for: entry.mode))
            if let grade = intakeGrade, grade != .ungraded {
                StatusPill(
                    text: grade.rawValue,
                    color: gradeTint(for: grade),
                    icon: gradeIcon(for: grade)
                )
            }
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
                    auditRowTitleBlock(for: entry, intakeGrade: qc.intakeGrade)
                    Spacer(minLength: 8)
                    auditRowActionsBlock(for: entry)
                }

                VStack(alignment: .leading, spacing: 6) {
                    auditRowTitleBlock(for: entry, intakeGrade: qc.intakeGrade)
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

            if qc.smart != nil || qc.battery != nil || qc.lock != nil {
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
        FlowLayout(spacing: 6, lineSpacing: 4) {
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
        }
    }

    private func gradeTint(for grade: HardwareGrade) -> Color {
        switch grade {
        case .gradeA: return .green
        case .gradeB: return .orange
        case .gradeC: return .red
        case .ungraded: return .secondary
        }
    }

    private func gradeIcon(for grade: HardwareGrade) -> String {
        switch grade {
        case .gradeA: return "checkmark.seal.fill"
        case .gradeB: return "exclamationmark.circle.fill"
        case .gradeC: return "exclamationmark.triangle.fill"
        case .ungraded: return "questionmark.circle"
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

    private func kpiStrip(stats: AuditSummaryStats, matchingCount: Int, ticketCount: Int) -> some View {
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
                subtitle: ticketCount > 0 ? "\(ticketCount) two-stage T2 ticket\(ticketCount == 1 ? "" : "s")" : "Per completed operation",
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
