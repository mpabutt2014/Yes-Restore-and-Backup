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

    private var filteredEntries: [AuditLogEntry] {
        guard !searchText.isEmpty else { return controller.auditEntries }
        return controller.auditEntries.filter { entry in
            entry.serial.localizedCaseInsensitiveContains(searchText)
            || entry.modelID.localizedCaseInsensitiveContains(searchText)
            || entry.modelName.localizedCaseInsensitiveContains(searchText)
            || entry.image.localizedCaseInsensitiveContains(searchText)
            || entry.mode.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("Filter by serial, model, image, or mode…", text: $searchText)
                    .textFieldStyle(.roundedBorder)

                Button {
                    controller.exportAuditCSV()
                } label: {
                    Label("Export CSV", systemImage: "square.and.arrow.up")
                }
                .disabled(controller.auditEntries.isEmpty)

                Button {
                    Task { await controller.refreshAuditLogs() }
                } label: {
                    Label("Reload", systemImage: "arrow.clockwise")
                }
            }
            .padding([.horizontal, .top], 20)

            if filteredEntries.isEmpty {
                ContentUnavailableView(
                    "No Audit Logs Yet",
                    systemImage: "list.bullet.clipboard",
                    description: Text("Restore and QC records logged by Recovery Mode or Target Disk Mode will appear here from \(controller.activeDrivePath)/logs/restore_history.csv.")
                )
            } else {
                List(filteredEntries) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Image(systemName: entry.isSuccess ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(entry.isSuccess ? .green : .red)
                            Text("\(entry.modelID) — \(entry.modelName)")
                                .font(.subheadline.bold())
                            Text(entry.mode.uppercased())
                                .font(.caption2.bold())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.15))
                                .clipShape(Capsule())
                            Spacer()
                            Text(entry.timestamp)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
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
                    }
                    .padding(.vertical, 4)
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle("Audit & QC History")
    }
}
