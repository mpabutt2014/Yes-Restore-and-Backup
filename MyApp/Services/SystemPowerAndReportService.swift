//
//  SystemPowerAndReportService.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import AppKit
import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
import IOKit.pwr_mgt
import PDFKit

/// Reference-counted native macOS sleep prevention via IOKit (`IOPMAssertionCreateWithName`).
/// Keeps the host Mac awake during long ASR restores, backups, downloads, or USB flashes.
@MainActor
final class SleepPreventionManager {
    static let shared = SleepPreventionManager()

    nonisolated(unsafe) private var assertionID: IOPMAssertionID = 0
    private var activeCount: Int = 0

    init() {}

    deinit {
        if assertionID != 0 {
            IOPMAssertionRelease(assertionID)
            assertionID = 0
        }
    }

    var isPreventingSleep: Bool {
        activeCount > 0 && assertionID != 0
    }

    func beginActivity(reason: String = "Yes Restore & Backup disk operation in progress") {
        if assertionID != 0 {
            activeCount += 1
            return
        }

        var newID: IOPMAssertionID = 0
        let status = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason as CFString,
            &newID
        )
        if status == kIOReturnSuccess {
            assertionID = newID
            activeCount += 1
        }
    }

    func endActivity() {
        activeCount = max(0, activeCount - 1)
        if activeCount == 0 && assertionID != 0 {
            IOPMAssertionRelease(assertionID)
            assertionID = 0
        }
    }

    func releaseAll() {
        activeCount = 0
        if assertionID != 0 {
            IOPMAssertionRelease(assertionID)
            assertionID = 0
        }
    }
}

/// Computes pre-flight free-space requirements for backups and official macOS downloads.
nonisolated enum DriveSpaceGuard {
    static let minimumBackupBytes: Int64 = 45 * 1_073_741_824
    static let minimumDownloadAndPackageBytes: Int64 = 38 * 1_073_741_824

    static func evaluate(drivePath: String, requiredBytes: Int64) -> DriveSpaceReport {
        let fm = FileManager.default
        guard fm.fileExists(atPath: drivePath) else {
            return DriveSpaceReport(
                drivePath: drivePath,
                isMounted: false,
                availableBytes: 0,
                totalBytes: 0,
                requiredBytes: requiredBytes
            )
        }
        let url = URL(fileURLWithPath: drivePath)
        let vals = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeTotalCapacityKey])
        let avail = Int64(vals?.volumeAvailableCapacity ?? 0)
        let total = Int64(vals?.volumeTotalCapacity ?? 0)
        return DriveSpaceReport(
            drivePath: drivePath,
            isMounted: true,
            availableBytes: avail,
            totalBytes: total,
            requiredBytes: requiredBytes
        )
    }

    static func requiredBytesForBackup(sourceUsedBytes: Int64) -> Int64 {
        // Staging APFS sparsebundle (~used + 20 GB headroom) + compressed DMG output (~0.8x used)
        let staging = max(minimumBackupBytes, sourceUsedBytes + (20 * 1_073_741_824))
        let compressedEstimate = max(18 * 1_073_741_824, Int64(Double(sourceUsedBytes) * 0.75))
        return staging + compressedEstimate
    }
}

/// Generates a clean, zero-dependency, printable 1-page PDF QC Certificate using native CoreGraphics.
@MainActor
enum QCPDFReportGenerator {
    static func generatePDFData(for entry: AuditLogEntry) -> Data? {
        let pageWidth: CGFloat = 612
        let pageHeight: CGFloat = 792
        var mediaBox = CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight)

        let pdfData = NSMutableData()
        guard let consumer = CGDataConsumer(data: pdfData as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            return nil
        }

        ctx.beginPDFPage(nil)

        // Flip to top-left origin via NSGraphicsContext for clean AppKit text & vector rendering
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx

        // Flip CGContext to match top-left coordinates
        ctx.translateBy(x: 0, y: pageHeight)
        ctx.scaleBy(x: 1, y: -1)

        // Header banner
        let headerRect = CGRect(x: 0, y: 0, width: pageWidth, height: 108)
        ctx.setFillColor(CGColor(red: 0.06, green: 0.14, blue: 0.31, alpha: 1.0))
        ctx.fill(headerRect)

        // Accent cyan strip
        ctx.setFillColor(CGColor(red: 0.04, green: 0.67, blue: 0.82, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 108, width: pageWidth, height: 4))

        drawText(
            AppMetadata.appName,
            in: CGRect(x: 42, y: 24, width: 380, height: 30),
            font: .systemFont(ofSize: 22, weight: .bold),
            color: .white
        )
        let certSubtitle: String = {
            let m = entry.mode.uppercased()
            if m.contains("M_SERIES") || m.contains("APPLE_SILICON") {
                return "APPLE SILICON (M-SERIES) RESTORE & QUALITY CONTROL CERTIFICATE"
            }
            if m.contains("T2_DFU") {
                return "INTEL T2 BRIDGEOS DFU & QUALITY CONTROL CERTIFICATE"
            }
            return "INTEL MAC RESTORE & QUALITY CONTROL CERTIFICATE"
        }()
        drawText(
            certSubtitle,
            in: CGRect(x: 42, y: 54, width: 440, height: 18),
            font: .systemFont(ofSize: 10, weight: .semibold),
            color: NSColor(calibratedWhite: 0.85, alpha: 1)
        )
        drawText(
            "Engine v\(AppMetadata.version) • Developed by \(AppMetadata.author)",
            in: CGRect(x: 42, y: 74, width: 420, height: 16),
            font: .systemFont(ofSize: 9, weight: .regular),
            color: NSColor(calibratedWhite: 0.72, alpha: 1)
        )

        // Pass / Fail Badge
        let badgeRect = CGRect(x: pageWidth - 152, y: 34, width: 110, height: 36)
        let badgePath = NSBezierPath(roundedRect: badgeRect, xRadius: 8, yRadius: 8)
        let badgeColor = entry.isSuccess
            ? NSColor(calibratedRed: 0.09, green: 0.68, blue: 0.42, alpha: 1)
            : NSColor(calibratedRed: 0.82, green: 0.20, blue: 0.20, alpha: 1)
        badgeColor.setFill()
        badgePath.fill()

        let badgeTitle = entry.isSuccess ? "QC PASSED" : "QC FAILED"
        drawCenteredText(
            badgeTitle,
            in: badgeRect,
            font: .systemFont(ofSize: 13, weight: .bold),
            color: .white
        )

        var y: CGFloat = 136

        // Device Identification Card
        y = drawSection(
            title: "1. Device Identification & Hardware Diagnostics",
            rows: [
                ("Serial Number", entry.serial),
                ("Mac Model Identifier", entry.modelID),
                ("Marketing Name", entry.modelName),
                ("Processor (CPU)", entry.cpu),
                ("Memory (RAM)", entry.ramGB == "0" || entry.ramGB.isEmpty ? "N/A (Target Disk Mode)" : "\(entry.ramGB) GB"),
                ("Internal Storage", entry.ssd),
                ("Disk SMART Health", entry.smart),
                ("Battery Cycle Count", entry.batteryCycles)
            ],
            startY: y,
            pageWidth: pageWidth
        )

        y += 22

        // Restore Operation Summary Card
        let operatorDisplay = entry.parsedOperator.map { "@\($0)" } ?? "Unattributed"
        let cleanNotes = entry.notesWithoutOperator
        y = drawSection(
            title: "2. macOS Deployment & Restore Verification",
            rows: [
                ("Deployment Mode", entry.mode),
                ("Restored OS Tier", entry.osLabel),
                ("Source Disk Image", entry.image),
                ("Restore Status", entry.status),
                ("Technician (Operator)", operatorDisplay),
                ("Elapsed Duration", entry.formattedDuration),
                ("Timestamp (UTC)", entry.timestamp),
                ("Technician Notes", cleanNotes.isEmpty ? "None" : cleanNotes)
            ],
            startY: y,
            pageWidth: pageWidth
        )

        // Sign-off footer box
        let signY: CGFloat = max(y + 24, 654)
        let boxRect = CGRect(x: 42, y: signY, width: pageWidth - 84, height: 76)
        let boxPath = NSBezierPath(roundedRect: boxRect, xRadius: 8, yRadius: 8)
        NSColor(calibratedWhite: 0.96, alpha: 1).setFill()
        boxPath.fill()
        NSColor(calibratedWhite: 0.84, alpha: 1).setStroke()
        boxPath.lineWidth = 1
        boxPath.stroke()

        drawText(
            "Technician Verification Sign-Off",
            in: CGRect(x: 56, y: signY + 12, width: 250, height: 18),
            font: .systemFont(ofSize: 10, weight: .semibold),
            color: NSColor(calibratedWhite: 0.25, alpha: 1)
        )
        let verifiedByLine: String
        if let op = entry.parsedOperator {
            verifiedByLine = "Verified By: @\(op)  (________________________)      Date: ___________________"
        } else {
            verifiedByLine = "Verified By: _______________________________      Date: ___________________"
        }
        drawText(
            verifiedByLine,
            in: CGRect(x: 56, y: signY + 42, width: pageWidth - 112, height: 20),
            font: .systemFont(ofSize: 10, weight: .regular),
            color: NSColor(calibratedWhite: 0.35, alpha: 1)
        )

        // Bottom copyright line
        drawText(
            "Generated by \(AppMetadata.appName) v\(AppMetadata.version) • \(AppMetadata.targetArchitecture) • Developed by \(AppMetadata.author)",
            in: CGRect(x: 42, y: pageHeight - 36, width: pageWidth - 84, height: 16),
            font: .systemFont(ofSize: 8.5, weight: .regular),
            color: NSColor(calibratedWhite: 0.48, alpha: 1)
        )

        NSGraphicsContext.restoreGraphicsState()
        ctx.endPDFPage()
        ctx.closePDF()
        return pdfData as Data
    }

    /// Generates a unified 1-page PDF QC Certificate for a two-stage Intel T2 refurbishment ticket,
    /// combining Stage 1 (Intel T2 BridgeOS DFU), Stage 2 (Intel TDM macOS Restore), and the
    /// Hardware Intake Scorecard.
    static func generateTwoStageTicketPDFData(
        for ticket: TwoStageRefurbTicket,
        intakeScorecard: HardwareIntakeScorecard? = nil
    ) -> Data? {
        let pageWidth: CGFloat = 612
        let pageHeight: CGFloat = 792
        var mediaBox = CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight)

        let pdfData = NSMutableData()
        guard let consumer = CGDataConsumer(data: pdfData as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            return nil
        }

        ctx.beginPDFPage(nil)

        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx

        ctx.translateBy(x: 0, y: pageHeight)
        ctx.scaleBy(x: 1, y: -1)

        // Header banner
        ctx.setFillColor(CGColor(red: 0.06, green: 0.14, blue: 0.31, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: pageWidth, height: 104))
        ctx.setFillColor(CGColor(red: 0.04, green: 0.67, blue: 0.82, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 104, width: pageWidth, height: 4))

        drawText(
            AppMetadata.appName,
            in: CGRect(x: 42, y: 20, width: 390, height: 28),
            font: .systemFont(ofSize: 21, weight: .bold),
            color: .white
        )
        drawText(
            "TWO-STAGE INTEL T2 REFURBISHMENT & QUALITY CONTROL CERTIFICATE",
            in: CGRect(x: 42, y: 50, width: 440, height: 17),
            font: .systemFont(ofSize: 9.5, weight: .semibold),
            color: NSColor(calibratedWhite: 0.85, alpha: 1)
        )
        drawText(
            "Engine v\(AppMetadata.version) • Developed by \(AppMetadata.author)",
            in: CGRect(x: 42, y: 70, width: 420, height: 15),
            font: .systemFont(ofSize: 8.8, weight: .regular),
            color: NSColor(calibratedWhite: 0.72, alpha: 1)
        )

        // Status Badge
        let badgeRect = CGRect(x: pageWidth - 154, y: 32, width: 112, height: 36)
        let badgePath = NSBezierPath(roundedRect: badgeRect, xRadius: 8, yRadius: 8)
        let hasFailure = (ticket.t2Entry?.isSuccess == false) || (ticket.tdmEntry?.isSuccess == false)
        let (badgeTitle, badgeColor): (String, NSColor) = {
            if ticket.isFullyCompleted {
                return ("QC PASSED", NSColor(calibratedRed: 0.09, green: 0.68, blue: 0.42, alpha: 1))
            }
            if hasFailure {
                return ("QC FAILED", NSColor(calibratedRed: 0.82, green: 0.20, blue: 0.20, alpha: 1))
            }
            return ("IN PROGRESS", NSColor(calibratedRed: 0.84, green: 0.54, blue: 0.10, alpha: 1))
        }()
        badgeColor.setFill()
        badgePath.fill()
        drawCenteredText(
            badgeTitle,
            in: badgeRect,
            font: .systemFont(ofSize: 12.5, weight: .bold),
            color: .white
        )

        let primary = ticket.tdmEntry ?? ticket.t2Entry
        let serialValue = !ticket.serial.isEmpty ? ticket.serial : (primary?.serial ?? "—")
        let ecidValue = ticket.ecid.isEmpty ? "—" : ticket.ecid
        let modelIDValue = [ticket.tdmEntry?.modelID, ticket.t2Entry?.modelID]
            .compactMap { $0 }
            .first(where: { !$0.isEmpty && $0 != "Unknown" }) ?? "—"
        let modelNameValue = !ticket.modelName.isEmpty ? ticket.modelName : (primary?.modelName ?? "—")
        let cpuValue = [ticket.tdmEntry?.cpu, ticket.t2Entry?.cpu]
            .compactMap { $0 }
            .first(where: { !$0.isEmpty && $0 != "N/A" }) ?? "N/A"
        let ramRaw = [ticket.tdmEntry?.ramGB, ticket.t2Entry?.ramGB]
            .compactMap { $0 }
            .first(where: { !$0.isEmpty && $0 != "0" }) ?? ""
        let ramDisplay = ramRaw.isEmpty ? "N/A (Target Disk Mode)" : "\(ramRaw) GB"
        let ssdValue = [ticket.tdmEntry?.ssd, ticket.t2Entry?.ssd]
            .compactMap { $0 }
            .first(where: { !$0.isEmpty && $0 != "N/A" }) ?? "N/A"
        let smartValue = [ticket.tdmEntry?.smart, ticket.t2Entry?.smart]
            .compactMap { $0 }
            .first(where: { !$0.isEmpty && $0 != "N/A" }) ?? "N/A"
        let batteryValue = [ticket.tdmEntry?.batteryCycles, ticket.t2Entry?.batteryCycles]
            .compactMap { $0 }
            .first(where: { !$0.isEmpty && $0 != "N/A" }) ?? "N/A"

        var y: CGFloat = 122

        // Section 1: Device Identification & Hardware Diagnostics
        y = drawSection(
            title: "1. Device Identification & Pipeline Summary",
            rows: [
                ("Serial / T2 ECID", "\(serialValue)  •  ECID: \(ecidValue)"),
                ("Mac Model", "\(modelIDValue)  •  \(modelNameValue)"),
                ("Processor & Memory", "\(cpuValue)  •  RAM: \(ramDisplay)"),
                ("Storage & SMART Health", "\(ssdValue)  •  SMART: \(smartValue)"),
                ("Battery & Pipeline Stage", "Cycles: \(batteryValue)  •  \(ticket.stageSummary)")
            ],
            startY: y,
            pageWidth: pageWidth,
            rowHeight: 20
        )

        y += 12

        // Section 2: Stage 1 — Intel T2 BridgeOS DFU
        let t2Status = ticket.t2Entry?.status ?? "Pending / Not Recorded"
        let t2Firmware: String = {
            guard let t2 = ticket.t2Entry else { return "—" }
            let label = [t2.osLabel, t2.image].filter { !$0.isEmpty }.joined(separator: " • ")
            return label.isEmpty ? t2.mode : "\(t2.mode) (\(label))"
        }()
        let t2OperatorAndDuration: String = {
            guard let t2 = ticket.t2Entry else { return "—" }
            let op = t2.parsedOperator.map { "@\($0)" } ?? "Unattributed"
            return "\(op)  •  Duration: \(t2.formattedDuration)  •  \(t2.timestamp)"
        }()
        let t2Notes = ticket.t2Entry.map { $0.notesWithoutOperator.isEmpty ? "None" : $0.notesWithoutOperator } ?? "—"

        y = drawSection(
            title: "2. Stage 1 — Intel T2 BridgeOS DFU Restore",
            rows: [
                ("Stage 1 Status", t2Status),
                ("BridgeOS Mode / IPSW", t2Firmware),
                ("Operator & Timing", t2OperatorAndDuration),
                ("Stage 1 Notes", t2Notes)
            ],
            startY: y,
            pageWidth: pageWidth,
            rowHeight: 20
        )

        y += 12

        // Section 3: Stage 2 — Intel TDM macOS Restore
        let tdmStatus = ticket.tdmEntry?.status ?? "Pending / Not Recorded"
        let tdmImage: String = {
            guard let tdm = ticket.tdmEntry else { return "—" }
            let parts = [tdm.osLabel, tdm.image].filter { !$0.isEmpty }
            return parts.isEmpty ? tdm.mode : parts.joined(separator: " • ")
        }()
        let tdmOperatorAndDuration: String = {
            guard let tdm = ticket.tdmEntry else { return "—" }
            let op = tdm.parsedOperator.map { "@\($0)" } ?? "Unattributed"
            return "\(op)  •  Duration: \(tdm.formattedDuration)  •  \(tdm.timestamp)"
        }()
        let tdmNotes = ticket.tdmEntry.map { $0.notesWithoutOperator.isEmpty ? "None" : $0.notesWithoutOperator } ?? "—"

        y = drawSection(
            title: "3. Stage 2 — Intel Target Disk Mode macOS Restore",
            rows: [
                ("Stage 2 Status", tdmStatus),
                ("Restored OS & Source DMG", tdmImage),
                ("Operator & Timing", tdmOperatorAndDuration),
                ("Stage 2 Notes", tdmNotes)
            ],
            startY: y,
            pageWidth: pageWidth,
            rowHeight: 20
        )

        y += 12

        // Section 4: Hardware Intake Scorecard
        let scorecardRows: [(String, String)]
        if let card = intakeScorecard {
            let functional = "Keyboard: \(card.keyboardOK ? "Pass" : "Issue")  •  Display: \(card.displayOK ? "Pass" : "Issue")  •  Ports: \(card.portsOK ? "Pass" : "Issue")"
            let security = "MDM: \(card.mdmStatus.isEmpty ? "Unchecked" : card.mdmStatus)  •  Activation Lock: \(card.activationLockStatus.isEmpty ? "Unchecked" : card.activationLockStatus)"
            scorecardRows = [
                ("Cosmetic Grade", card.cosmeticGrade.rawValue),
                ("Functional Checks", functional),
                ("MDM & Activation Lock", security),
                ("Intake Notes", card.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "None" : card.notes)
            ]
        } else {
            let combinedNotes = [ticket.tdmEntry?.notesWithoutOperator, ticket.t2Entry?.notesWithoutOperator]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
                .joined(separator: " | ")
            let extractedGrade = Self.extractGradeFromNotes(combinedNotes) ?? "Ungraded / See Notes"
            let extractedSecurity = Self.extractSecurityFromNotes(combinedNotes) ?? "Verify in OOBE / MDM Check"
            scorecardRows = [
                ("Cosmetic Grade", extractedGrade),
                ("Functional Checks", "Keyboard / Display / Ports — Verified at Bench Intake"),
                ("MDM & Activation Lock", extractedSecurity),
                ("Recorded Intake Details", combinedNotes.isEmpty ? "No intake notes recorded" : combinedNotes)
            ]
        }

        y = drawSection(
            title: "4. Hardware Intake Scorecard & Readiness",
            rows: scorecardRows,
            startY: y,
            pageWidth: pageWidth,
            rowHeight: 20
        )

        // Sign-off footer box
        let signY: CGFloat = max(y + 14, 672)
        let boxRect = CGRect(x: 42, y: signY, width: pageWidth - 84, height: 68)
        let boxPath = NSBezierPath(roundedRect: boxRect, xRadius: 8, yRadius: 8)
        NSColor(calibratedWhite: 0.96, alpha: 1).setFill()
        boxPath.fill()
        NSColor(calibratedWhite: 0.84, alpha: 1).setStroke()
        boxPath.lineWidth = 1
        boxPath.stroke()

        drawText(
            "Two-Stage Refurbishment Technician Sign-Off",
            in: CGRect(x: 56, y: signY + 10, width: 320, height: 16),
            font: .systemFont(ofSize: 9.8, weight: .semibold),
            color: NSColor(calibratedWhite: 0.25, alpha: 1)
        )
        let primaryOperator = ticket.tdmEntry?.parsedOperator ?? ticket.t2Entry?.parsedOperator
        let verifiedByLine: String
        if let op = primaryOperator {
            verifiedByLine = "Verified By: @\(op)  (________________________)      Date: ___________________"
        } else {
            verifiedByLine = "Verified By: _______________________________      Date: ___________________"
        }
        drawText(
            verifiedByLine,
            in: CGRect(x: 56, y: signY + 36, width: pageWidth - 112, height: 18),
            font: .systemFont(ofSize: 9.8, weight: .regular),
            color: NSColor(calibratedWhite: 0.35, alpha: 1)
        )

        // Bottom copyright line
        drawText(
            "Generated by \(AppMetadata.appName) v\(AppMetadata.version) • \(AppMetadata.targetArchitecture) • Developed by \(AppMetadata.author)",
            in: CGRect(x: 42, y: pageHeight - 32, width: pageWidth - 84, height: 15),
            font: .systemFont(ofSize: 8.5, weight: .regular),
            color: NSColor(calibratedWhite: 0.48, alpha: 1)
        )

        NSGraphicsContext.restoreGraphicsState()
        ctx.endPDFPage()
        ctx.closePDF()
        return pdfData as Data
    }

    /// Exports a unified 1-page Two-Stage Intel T2 + TDM QC Certificate PDF directly to `url`.
    @discardableResult
    static func exportTwoStageTicketCertificate(
        ticket: TwoStageRefurbTicket,
        intakeScorecard: HardwareIntakeScorecard? = nil,
        to url: URL
    ) -> Bool {
        guard let pdfData = generateTwoStageTicketPDFData(for: ticket, intakeScorecard: intakeScorecard) else {
            return false
        }
        do {
            try pdfData.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private static func extractGradeFromNotes(_ notes: String) -> String? {
        for grade in HardwareGrade.allCases where grade != .ungraded {
            if notes.localizedCaseInsensitiveContains(grade.rawValue) {
                return grade.rawValue
            }
        }
        return nil
    }

    private static func extractSecurityFromNotes(_ notes: String) -> String? {
        var found: [String] = []
        for token in notes.components(separatedBy: CharacterSet(charactersIn: "|•")) {
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.localizedCaseInsensitiveContains("MDM:") || trimmed.localizedCaseInsensitiveContains("ActLock:") || trimmed.localizedCaseInsensitiveContains("Lock:") {
                found.append(trimmed)
            }
        }
        return found.isEmpty ? nil : found.joined(separator: "  •  ")
    }

    private static func drawSection(
        title: String,
        rows: [(String, String)],
        startY: CGFloat,
        pageWidth: CGFloat,
        rowHeight: CGFloat = 25
    ) -> CGFloat {
        drawText(
            title,
            in: CGRect(x: 42, y: startY, width: pageWidth - 84, height: 20),
            font: .systemFont(ofSize: rowHeight < 22 ? 11.5 : 13, weight: .bold),
            color: NSColor(calibratedRed: 0.06, green: 0.14, blue: 0.31, alpha: 1)
        )

        var y = startY + (rowHeight < 22 ? 22 : 26)
        let tableX: CGFloat = 42
        let tableW = pageWidth - 84
        let fontSize: CGFloat = rowHeight < 22 ? 9.2 : 10
        let textTopOffset: CGFloat = max(3, (rowHeight - (fontSize + 4)) / 2)

        for (index, row) in rows.enumerated() {
            let rowRect = CGRect(x: tableX, y: y, width: tableW, height: rowHeight)
            if index % 2 == 0 {
                NSColor(calibratedWhite: 0.97, alpha: 1).setFill()
                NSBezierPath(rect: rowRect).fill()
            }
            NSColor(calibratedWhite: 0.88, alpha: 1).setStroke()
            let bottomLine = NSBezierPath()
            bottomLine.move(to: NSPoint(x: tableX, y: y + rowHeight))
            bottomLine.line(to: NSPoint(x: tableX + tableW, y: y + rowHeight))
            bottomLine.lineWidth = 0.6
            bottomLine.stroke()

            drawText(
                row.0,
                in: CGRect(x: tableX + 10, y: y + textTopOffset, width: 175, height: rowHeight - textTopOffset),
                font: .systemFont(ofSize: fontSize, weight: .semibold),
                color: NSColor(calibratedWhite: 0.30, alpha: 1)
            )
            drawText(
                row.1,
                in: CGRect(x: tableX + 190, y: y + textTopOffset, width: tableW - 200, height: rowHeight - textTopOffset),
                font: .monospacedSystemFont(ofSize: fontSize, weight: .regular),
                color: NSColor(calibratedWhite: 0.12, alpha: 1)
            )
            y += rowHeight
        }
        return y
    }

    private static func drawText(_ text: String, in rect: CGRect, font: NSFont, color: NSColor) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: style
        ]
        (text as NSString).draw(in: rect, withAttributes: attrs)
    }

    private static func drawCenteredText(_ text: String, in rect: CGRect, font: NSFont, color: NSColor) {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: style
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let centeredRect = CGRect(
            x: rect.origin.x,
            y: rect.origin.y + (rect.height - size.height) / 2,
            width: rect.width,
            height: size.height
        )
        (text as NSString).draw(in: centeredRect, withAttributes: attrs)
    }
}

typealias PDFReportGenerator = QCPDFReportGenerator

// MARK: - Multi-Mac Completion Audio & Voice Alerts (Phase C1)

@MainActor
final class BenchCompletionAlertService {
    static let shared = BenchCompletionAlertService()
    static let chimeEnabledKey = "yesrb.completionChimeEnabled"
    static let voiceEnabledKey = "yesrb.completionVoiceEnabled"

    private lazy var synthesizer = AVSpeechSynthesizer()

    var isChimeEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: Self.chimeEnabledKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: Self.chimeEnabledKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: Self.chimeEnabledKey) }
    }

    var isVoiceEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: Self.voiceEnabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.voiceEnabledKey) }
    }

    func announceCompletion(deviceLabel: String, modeLabel: String, succeeded: Bool) {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }

        if isChimeEnabled {
            let soundName = NSSound.Name(succeeded ? "Glass" : "Basso")
            NSSound(named: soundName)?.play()
        }

        if isVoiceEnabled {
            let cleanLabel = deviceLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            let subject = cleanLabel.isEmpty ? modeLabel : cleanLabel
            let spokenText = succeeded
                ? "\(subject) complete. Ready to unplug."
                : "\(subject) failed. Check status."
            let utterance = AVSpeechUtterance(string: spokenText)
            utterance.rate = AVSpeechUtteranceDefaultSpeechRate
            synthesizer.speak(utterance)
        }
    }
}

// MARK: - Barcode / Serial Scanner Normalizer (Phase C3)

nonisolated enum SerialBarcodeNormalizer {
    /// Normalizes raw USB barcode scanner input (e.g. Apple box labels prefixed with `"S"`,
    /// trailing CR/LF, or spaces) into a clean uppercase Apple serial string.
    static func normalize(_ raw: String) -> String {
        let stripped = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
            .filter { $0.isASCII && ($0.isLetter || $0.isNumber) }

        // Apple retail/box 1D/2D serial barcodes prepend "S" before a 10-char (Apple Silicon) or
        // 12-char (Intel) serial, producing 11 or 13 characters total. Never strip "S" from a
        // 12-character string because valid 12-char Intel serials can start with "S".
        if stripped.hasPrefix("S"), (stripped.count == 11 || stripped.count == 13) {
            return String(stripped.dropFirst())
        }
        return stripped
    }

    static func isPlausibleAppleSerial(_ serial: String) -> Bool {
        let cleaned = normalize(serial)
        guard (10...12).contains(cleaned.count) else { return false }
        let hasLetter = cleaned.contains(where: \.isLetter)
        let hasDigit = cleaned.contains(where: \.isNumber)
        return hasLetter && hasDigit
    }
}

// MARK: - Thermal QC Sticker & QR Label Generator (Phase C3)

/// Generates a compact 2.25" × 1.25" (162 × 90 pt) thermal QC sticker PDF with a scannable QR code
/// for Dymo / Zebra / Brother bench label printers, plus 1-click native macOS print support.
@MainActor
enum QCLabelGenerator {
    static let labelWidthPt: CGFloat = 162   // 2.25 in @ 72 dpi
    static let labelHeightPt: CGFloat = 90   // 1.25 in @ 72 dpi

    private nonisolated static let sharedCIContext = CIContext(options: [.useSoftwareRenderer: false])

    static func availablePrinterNames() -> [String] {
        NSPrinter.printerNames
    }

    nonisolated static func qrPayload(for entry: AuditLogEntry) -> String {
        let op = entry.parsedOperator ?? "unattributed"
        let shortDate = String(entry.timestamp.prefix(10))
        return "YESRB|SN=\(entry.serial)|MODEL=\(entry.modelID)|OS=\(entry.osLabel)|STATUS=\(entry.status.uppercased())|TECH=\(op)|DATE=\(shortDate)"
    }

    nonisolated static func generateQRImage(from payload: String, scale: CGFloat = 6) -> CGImage? {
        guard let data = payload.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else {
            return nil
        }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let outputImage = filter.outputImage else { return nil }
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return Self.sharedCIContext.createCGImage(scaled, from: scaled.extent)
    }

    static func generateThermalLabelPDFData(for entry: AuditLogEntry) -> Data? {
        var mediaBox = CGRect(x: 0, y: 0, width: labelWidthPt, height: labelHeightPt)
        let pdfData = NSMutableData()
        guard let consumer = CGDataConsumer(data: pdfData as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            return nil
        }

        ctx.beginPDFPage(nil)
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx

        ctx.translateBy(x: 0, y: labelHeightPt)
        ctx.scaleBy(x: 1, y: -1)

        // Outer crisp border
        let borderRect = CGRect(x: 3, y: 3, width: labelWidthPt - 6, height: labelHeightPt - 6)
        let borderPath = NSBezierPath(roundedRect: borderRect, xRadius: 4, yRadius: 4)
        NSColor.white.setFill()
        borderPath.fill()
        NSColor(calibratedWhite: 0.78, alpha: 1).setStroke()
        borderPath.lineWidth = 0.75
        borderPath.stroke()

        // Left-side QR Code
        let qrSize: CGFloat = 58
        let qrRect = CGRect(x: 7, y: 16, width: qrSize, height: qrSize)
        if let qrImage = generateQRImage(from: qrPayload(for: entry), scale: 6) {
            ctx.saveGState()
            ctx.interpolationQuality = .none
            ctx.translateBy(x: 0, y: qrRect.origin.y + qrRect.height + qrRect.origin.y)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(qrImage, in: qrRect)
            ctx.restoreGState()
        }

        // Right-side metadata column
        let textX: CGFloat = 70
        let textW: CGFloat = labelWidthPt - textX - 6

        // Status pill
        let pillRect = CGRect(x: textX, y: 7, width: 42, height: 12)
        let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: 3, yRadius: 3)
        let pillColor = entry.isSuccess
            ? NSColor(calibratedRed: 0.09, green: 0.65, blue: 0.38, alpha: 1)
            : NSColor(calibratedRed: 0.80, green: 0.18, blue: 0.18, alpha: 1)
        pillColor.setFill()
        pillPath.fill()

        drawLabelText(
            entry.isSuccess ? "QC PASS" : "QC FAIL",
            in: CGRect(x: textX + 2, y: 8.5, width: 38, height: 10),
            font: .systemFont(ofSize: 7, weight: .bold),
            color: .white,
            alignment: .center
        )

        let shortDate = String(entry.timestamp.prefix(10))
        drawLabelText(
            shortDate,
            in: CGRect(x: textX + 44, y: 8.5, width: textW - 44, height: 10),
            font: .monospacedSystemFont(ofSize: 6.5, weight: .regular),
            color: NSColor(calibratedWhite: 0.35, alpha: 1),
            alignment: .right
        )

        // Serial Number (bold monospace)
        drawLabelText(
            entry.serial.isEmpty ? "UNKNOWN SERIAL" : entry.serial,
            in: CGRect(x: textX, y: 22, width: textW, height: 13),
            font: .monospacedSystemFont(ofSize: 8.5, weight: .bold),
            color: .black
        )

        // Model
        let modelLine = entry.modelName.isEmpty ? entry.modelID : "\(entry.modelID) • \(entry.modelName)"
        drawLabelText(
            modelLine,
            in: CGRect(x: textX, y: 36, width: textW, height: 12),
            font: .systemFont(ofSize: 7, weight: .semibold),
            color: NSColor(calibratedWhite: 0.18, alpha: 1)
        )

        // macOS tier
        drawLabelText(
            entry.osLabel.isEmpty ? entry.image : entry.osLabel,
            in: CGRect(x: textX, y: 49, width: textW, height: 11),
            font: .systemFont(ofSize: 6.8, weight: .regular),
            color: NSColor(calibratedWhite: 0.28, alpha: 1)
        )

        // Technician + Mode
        let techLine = "Tech: \(entry.parsedOperator.map { "@\($0)" } ?? "—") • \(entry.mode)"
        drawLabelText(
            techLine,
            in: CGRect(x: textX, y: 62, width: textW, height: 11),
            font: .systemFont(ofSize: 6.5, weight: .medium),
            color: NSColor(calibratedWhite: 0.35, alpha: 1)
        )

        // Micro footer
        drawLabelText(
            "Yes Restore & Backup",
            in: CGRect(x: 7, y: 76, width: labelWidthPt - 14, height: 9),
            font: .systemFont(ofSize: 5.8, weight: .semibold),
            color: NSColor(calibratedWhite: 0.48, alpha: 1),
            alignment: .left
        )

        NSGraphicsContext.restoreGraphicsState()
        ctx.endPDFPage()
        ctx.closePDF()
        return pdfData as Data
    }

    @discardableResult
    static func printThermalLabel(
        for entry: AuditLogEntry,
        preferredPrinterName: String = "",
        silent: Bool = false
    ) -> Bool {
        let trimmedPrinterName = preferredPrinterName.trimmingCharacters(in: .whitespacesAndNewlines)
        let matchedPrinter: NSPrinter? = trimmedPrinterName.isEmpty
            ? nil
            : NSPrinter(name: trimmedPrinterName)

        if silent {
            guard matchedPrinter != nil else {
                return false
            }
        }

        guard let pdfData = generateThermalLabelPDFData(for: entry),
              let pdfDoc = PDFDocument(data: pdfData) else {
            return false
        }
        let printInfo = NSPrintInfo.shared.copy() as? NSPrintInfo ?? NSPrintInfo()
        printInfo.paperSize = NSSize(width: labelWidthPt, height: labelHeightPt)
        printInfo.topMargin = 0
        printInfo.bottomMargin = 0
        printInfo.leftMargin = 0
        printInfo.rightMargin = 0
        printInfo.isHorizontallyCentered = true
        printInfo.isVerticallyCentered = true
        if let matchedPrinter {
            printInfo.printer = matchedPrinter
        }

        guard let op = pdfDoc.printOperation(for: printInfo, scalingMode: .pageScaleToFit, autoRotate: true) else {
            return false
        }
        op.showsPrintPanel = !silent
        op.showsProgressPanel = !silent
        return op.run()
    }

    private static func drawLabelText(
        _ text: String,
        in rect: CGRect,
        font: NSFont,
        color: NSColor,
        alignment: NSTextAlignment = .left
    ) {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: style
        ]
        (text as NSString).draw(in: rect, withAttributes: attrs)
    }
}
