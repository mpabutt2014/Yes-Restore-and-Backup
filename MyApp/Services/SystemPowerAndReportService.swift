//
//  SystemPowerAndReportService.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import AppKit
import CoreGraphics
import Foundation
import IOKit.pwr_mgt

/// Reference-counted native macOS sleep prevention via IOKit (`IOPMAssertionCreateWithName`).
/// Keeps the host Mac awake during long ASR restores, backups, downloads, or USB flashes.
@MainActor
final class SleepPreventionManager {
    nonisolated(unsafe) private var assertionID: IOPMAssertionID = 0
    private var activeCount: Int = 0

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
        activeCount += 1
        guard assertionID == 0 else { return }

        var newID: IOPMAssertionID = 0
        let status = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason as CFString,
            &newID
        )
        if status == kIOReturnSuccess {
            assertionID = newID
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
        y = drawSection(
            title: "2. macOS Deployment & Restore Verification",
            rows: [
                ("Deployment Mode", entry.mode),
                ("Restored OS Tier", entry.osLabel),
                ("Source Disk Image", entry.image),
                ("Restore Status", entry.status),
                ("Elapsed Duration", entry.formattedDuration),
                ("Timestamp (UTC)", entry.timestamp),
                ("Technician Notes", entry.notes.isEmpty ? "None" : entry.notes)
            ],
            startY: y,
            pageWidth: pageWidth
        )

        // Sign-off footer box
        let signY: CGFloat = max(y + 30, 650)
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
        drawText(
            "Verified By: _______________________________      Date: ___________________",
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

    private static func drawSection(
        title: String,
        rows: [(String, String)],
        startY: CGFloat,
        pageWidth: CGFloat
    ) -> CGFloat {
        drawText(
            title,
            in: CGRect(x: 42, y: startY, width: pageWidth - 84, height: 22),
            font: .systemFont(ofSize: 13, weight: .bold),
            color: NSColor(calibratedRed: 0.06, green: 0.14, blue: 0.31, alpha: 1)
        )

        var y = startY + 26
        let tableX: CGFloat = 42
        let tableW = pageWidth - 84
        let rowH: CGFloat = 25

        for (index, row) in rows.enumerated() {
            let rowRect = CGRect(x: tableX, y: y, width: tableW, height: rowH)
            if index % 2 == 0 {
                NSColor(calibratedWhite: 0.97, alpha: 1).setFill()
                NSBezierPath(rect: rowRect).fill()
            }
            NSColor(calibratedWhite: 0.88, alpha: 1).setStroke()
            let bottomLine = NSBezierPath()
            bottomLine.move(to: NSPoint(x: tableX, y: y + rowH))
            bottomLine.line(to: NSPoint(x: tableX + tableW, y: y + rowH))
            bottomLine.lineWidth = 0.6
            bottomLine.stroke()

            drawText(
                row.0,
                in: CGRect(x: tableX + 10, y: y + 5, width: 175, height: 16),
                font: .systemFont(ofSize: 10, weight: .semibold),
                color: NSColor(calibratedWhite: 0.30, alpha: 1)
            )
            drawText(
                row.1,
                in: CGRect(x: tableX + 190, y: y + 5, width: tableW - 200, height: 16),
                font: .monospacedSystemFont(ofSize: 10, weight: .regular),
                color: NSColor(calibratedWhite: 0.12, alpha: 1)
            )
            y += rowH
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
