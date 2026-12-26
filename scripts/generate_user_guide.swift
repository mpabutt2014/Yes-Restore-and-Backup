#!/usr/bin/env swift
//
//  generate_user_guide.swift
//  Yes Restore & Backup — Official User & Technician Guide PDF Generator (v3.2.0)
//  Developed by Muhammad Muzammal Ashraf
//

import AppKit
import CoreGraphics
import CoreText
import Foundation
import PDFKit

// MARK: - Design Tokens

let pageWidth: CGFloat = 612   // US Letter 8.5 in
let pageHeight: CGFloat = 792  // US Letter 11.0 in
let marginX: CGFloat = 46
let contentWidth: CGFloat = pageWidth - (marginX * 2)

let navyPrimary = NSColor(calibratedRed: 0.08, green: 0.16, blue: 0.30, alpha: 1.0)
let blueAccent = NSColor(calibratedRed: 0.11, green: 0.44, blue: 0.85, alpha: 1.0)
let tealAccent = NSColor(calibratedRed: 0.07, green: 0.56, blue: 0.56, alpha: 1.0)
let amberAccent = NSColor(calibratedRed: 0.82, green: 0.48, blue: 0.05, alpha: 1.0)
let greenAccent = NSColor(calibratedRed: 0.12, green: 0.58, blue: 0.30, alpha: 1.0)
let inkDark = NSColor(calibratedRed: 0.12, green: 0.14, blue: 0.18, alpha: 1.0)
let inkMuted = NSColor(calibratedRed: 0.38, green: 0.42, blue: 0.49, alpha: 1.0)
let cardBG = NSColor(calibratedRed: 0.96, green: 0.97, blue: 0.99, alpha: 1.0)
let cardBorder = NSColor(calibratedRed: 0.85, green: 0.88, blue: 0.93, alpha: 1.0)
let dividerColor = NSColor(calibratedRed: 0.88, green: 0.90, blue: 0.94, alpha: 1.0)

// MARK: - CoreText Exact Measurement & Drawing

func exactHeight(of attr: NSAttributedString, width: CGFloat) -> CGFloat {
    let framesetter = CTFramesetterCreateWithAttributedString(attr)
    let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
        framesetter,
        CFRange(location: 0, length: attr.length),
        nil,
        CGSize(width: width, height: 10000),
        nil
    )
    return ceil(suggested.height) + 4
}

final class GuideBuilder {
    let pdfData = NSMutableData()
    let ctx: CGContext
    var pageNumber = 0
    var cursorY: CGFloat = 0

    init() {
        var box = CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight)
        guard let consumer = CGDataConsumer(data: pdfData as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else {
            fatalError("Unable to create PDF CGContext")
        }
        self.ctx = context
    }

    func beginPage(sectionTag: String? = nil, isCover: Bool = false) {
        pageNumber += 1
        ctx.beginPDFPage(nil)
        ctx.saveGState()
        ctx.translateBy(x: 0, y: pageHeight)
        ctx.scaleBy(x: 1, y: -1)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)

        if !isCover {
            if let tag = sectionTag {
                drawText(
                    tag.uppercased(),
                    in: CGRect(x: marginX, y: 26, width: contentWidth - 155, height: 14),
                    font: .systemFont(ofSize: 8.2, weight: .bold),
                    color: blueAccent
                )
            }
            drawText(
                "Yes Restore & Backup • v3.2.0",
                in: CGRect(x: pageWidth - marginX - 150, y: 26, width: 150, height: 14),
                font: .systemFont(ofSize: 8.2, weight: .medium),
                color: inkMuted,
                alignment: .right
            )
            drawLine(from: CGPoint(x: marginX, y: 44), to: CGPoint(x: pageWidth - marginX, y: 44), color: dividerColor, width: 0.8)

            drawLine(from: CGPoint(x: marginX, y: pageHeight - 42), to: CGPoint(x: pageWidth - marginX, y: pageHeight - 42), color: dividerColor, width: 0.7)
            drawText(
                "Developed by Muhammad Muzammal Ashraf • Universal macOS (arm64 + x86_64)",
                in: CGRect(x: marginX, y: pageHeight - 34, width: contentWidth - 80, height: 14),
                font: .systemFont(ofSize: 8, weight: .regular),
                color: inkMuted
            )
            drawText(
                "Page \(pageNumber)",
                in: CGRect(x: pageWidth - marginX - 70, y: pageHeight - 34, width: 70, height: 14),
                font: .systemFont(ofSize: 8.5, weight: .semibold),
                color: navyPrimary,
                alignment: .right
            )
            cursorY = 58
        } else {
            cursorY = 0
        }
    }

    func endPage() {
        NSGraphicsContext.restoreGraphicsState()
        ctx.restoreGState()
        ctx.endPDFPage()
    }

    func finish(to url: URL) throws {
        ctx.closePDF()
        try (pdfData as Data).write(to: url, options: .atomic)
    }

    func drawLine(from p1: CGPoint, to p2: CGPoint, color: NSColor, width: CGFloat = 1) {
        ctx.saveGState()
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(width)
        ctx.move(to: p1)
        ctx.addLine(to: p2)
        ctx.strokePath()
        ctx.restoreGState()
    }

    func fillRoundedRect(_ rect: CGRect, radius: CGFloat, fill: NSColor, stroke: NSColor? = nil, lineWidth: CGFloat = 1) {
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        fill.setFill()
        path.fill()
        if let stroke {
            stroke.setStroke()
            path.lineWidth = lineWidth
            path.stroke()
        }
    }

    func makeAttr(
        _ text: String,
        font: NSFont,
        color: NSColor,
        alignment: NSTextAlignment = .left,
        lineSpacing: CGFloat = 2.4
    ) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineSpacing = lineSpacing
        return NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: style
        ])
    }

    @discardableResult
    func drawText(
        _ text: String,
        in rect: CGRect,
        font: NSFont,
        color: NSColor,
        alignment: NSTextAlignment = .left,
        lineSpacing: CGFloat = 2.4
    ) -> CGFloat {
        let attr = makeAttr(text, font: font, color: color, alignment: alignment, lineSpacing: lineSpacing)
        let h = exactHeight(of: attr, width: rect.width)
        attr.draw(with: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: max(rect.height, h + 6)), options: [.usesLineFragmentOrigin, .usesFontLeading])
        return h
    }

    func measureText(_ text: String, width: CGFloat, font: NSFont, lineSpacing: CGFloat = 2.4) -> CGFloat {
        exactHeight(of: makeAttr(text, font: font, color: inkDark, lineSpacing: lineSpacing), width: width)
    }

    func sectionHeading(_ number: String, _ title: String, subtitle: String? = nil) {
        let h = drawText(
            "\(number)  \(title)",
            in: CGRect(x: marginX, y: cursorY, width: contentWidth, height: 24),
            font: .systemFont(ofSize: 16.5, weight: .bold),
            color: navyPrimary
        )
        cursorY += h + 1
        if let subtitle {
            let sh = drawText(
                subtitle,
                in: CGRect(x: marginX, y: cursorY, width: contentWidth, height: 16),
                font: .systemFont(ofSize: 9.3, weight: .regular),
                color: inkMuted
            )
            cursorY += sh + 4
        }
        drawLine(from: CGPoint(x: marginX, y: cursorY), to: CGPoint(x: marginX + 64, y: cursorY), color: blueAccent, width: 2.5)
        cursorY += 10
    }

    func subHeading(_ title: String, color: NSColor = navyPrimary) {
        let h = drawText(
            title,
            in: CGRect(x: marginX, y: cursorY, width: contentWidth, height: 18),
            font: .systemFont(ofSize: 11.4, weight: .bold),
            color: color
        )
        cursorY += h + 3
    }

    func paragraph(_ text: String, spacingAfter: CGFloat = 7) {
        let h = drawText(
            text,
            in: CGRect(x: marginX, y: cursorY, width: contentWidth, height: 16),
            font: .systemFont(ofSize: 9.2, weight: .regular),
            color: inkDark,
            lineSpacing: 2.4
        )
        cursorY += h + spacingAfter
    }

    func bulletList(_ items: [(bold: String, body: String)], bulletColor: NSColor = blueAccent, spacingAfter: CGFloat = 7) {
        for item in items {
            let full = NSMutableAttributedString()
            let style = NSMutableParagraphStyle()
            style.lineSpacing = 2.2
            full.append(NSAttributedString(string: "• ", attributes: [
                .font: NSFont.systemFont(ofSize: 9.8, weight: .bold),
                .foregroundColor: bulletColor,
                .paragraphStyle: style
            ]))
            if !item.bold.isEmpty {
                full.append(NSAttributedString(string: item.bold + " ", attributes: [
                    .font: NSFont.systemFont(ofSize: 9.0, weight: .semibold),
                    .foregroundColor: inkDark,
                    .paragraphStyle: style
                ]))
            }
            full.append(NSAttributedString(string: item.body, attributes: [
                .font: NSFont.systemFont(ofSize: 9.0, weight: .regular),
                .foregroundColor: inkDark,
                .paragraphStyle: style
            ]))
            let h = exactHeight(of: full, width: contentWidth - 10)
            full.draw(with: CGRect(x: marginX + 6, y: cursorY, width: contentWidth - 10, height: h + 6), options: [.usesLineFragmentOrigin, .usesFontLeading])
            cursorY += h + 3.5
        }
        cursorY += spacingAfter
    }

    func calloutBox(title: String, body: String, accent: NSColor, spacingAfter: CGFloat = 9) {
        let innerW = contentWidth - 28
        let titleH = measureText(title, width: innerW, font: .systemFont(ofSize: 9.6, weight: .bold))
        let bodyH = measureText(body, width: innerW, font: .systemFont(ofSize: 8.8, weight: .regular), lineSpacing: 2.2)
        let boxH = titleH + bodyH + 16

        let rect = CGRect(x: marginX, y: cursorY, width: contentWidth, height: boxH)
        fillRoundedRect(rect, radius: 6, fill: accent.withAlphaComponent(0.07), stroke: accent.withAlphaComponent(0.32), lineWidth: 0.9)
        fillRoundedRect(CGRect(x: marginX, y: cursorY, width: 4, height: boxH), radius: 2, fill: accent)

        drawText(title, in: CGRect(x: marginX + 14, y: cursorY + 7, width: innerW, height: titleH), font: .systemFont(ofSize: 9.6, weight: .bold), color: accent)
        drawText(body, in: CGRect(x: marginX + 14, y: cursorY + 9 + titleH, width: innerW, height: bodyH), font: .systemFont(ofSize: 8.8, weight: .regular), color: inkDark, lineSpacing: 2.2)
        cursorY += boxH + spacingAfter
    }

    func codeBlock(_ lines: [String], spacingAfter: CGFloat = 9) {
        let text = lines.joined(separator: "\n")
        let innerW = contentWidth - 22
        let font = NSFont.monospacedSystemFont(ofSize: 8.1, weight: .regular)
        let h = measureText(text, width: innerW, font: font, lineSpacing: 2.1)
        let boxH = h + 15
        fillRoundedRect(CGRect(x: marginX, y: cursorY, width: contentWidth, height: boxH), radius: 6, fill: NSColor(calibratedRed: 0.11, green: 0.13, blue: 0.18, alpha: 1.0))
        drawText(text, in: CGRect(x: marginX + 11, y: cursorY + 7, width: innerW, height: h), font: font, color: NSColor(calibratedRed: 0.88, green: 0.94, blue: 1.0, alpha: 1.0), lineSpacing: 2.1)
        cursorY += boxH + spacingAfter
    }

    func table(headers: [String], rows: [[String]], colRatios: [CGFloat], spacingAfter: CGFloat = 9) {
        let widths = colRatios.map { $0 * contentWidth }
        let headerH: CGFloat = 21
        fillRoundedRect(CGRect(x: marginX, y: cursorY, width: contentWidth, height: headerH), radius: 4, fill: navyPrimary)

        var x = marginX
        for (i, h) in headers.enumerated() {
            drawText(h, in: CGRect(x: x + 7, y: cursorY + 4.5, width: widths[i] - 14, height: 14), font: .systemFont(ofSize: 8.4, weight: .bold), color: .white)
            x += widths[i]
        }
        cursorY += headerH

        for (rIdx, row) in rows.enumerated() {
            var maxRowH: CGFloat = 14
            for (cIdx, cell) in row.enumerated() {
                let f = cIdx == 0 ? NSFont.systemFont(ofSize: 8.3, weight: .semibold) : NSFont.systemFont(ofSize: 8.2, weight: .regular)
                let h = measureText(cell, width: widths[cIdx] - 14, font: f, lineSpacing: 1.7)
                if h > maxRowH { maxRowH = h }
            }
            let rowH = maxRowH + 7
            let bg = rIdx % 2 == 0 ? cardBG : NSColor.white
            fillRoundedRect(CGRect(x: marginX, y: cursorY, width: contentWidth, height: rowH), radius: 0, fill: bg, stroke: cardBorder, lineWidth: 0.5)

            var cx = marginX
            for (cIdx, cell) in row.enumerated() {
                let f = cIdx == 0 ? NSFont.systemFont(ofSize: 8.3, weight: .semibold) : NSFont.systemFont(ofSize: 8.2, weight: .regular)
                let c = cIdx == 0 ? navyPrimary : inkDark
                drawText(cell, in: CGRect(x: cx + 7, y: cursorY + 3.5, width: widths[cIdx] - 14, height: maxRowH), font: f, color: c, lineSpacing: 1.7)
                cx += widths[cIdx]
            }
            cursorY += rowH
        }
        cursorY += spacingAfter
    }
}

// MARK: - Build 8-Page Guide (v3.2.0)

let guide = GuideBuilder()

// ===================== PAGE 1: COVER =====================
guide.beginPage(isCover: true)

guide.fillRoundedRect(CGRect(x: 0, y: 0, width: pageWidth, height: 315), radius: 0, fill: navyPrimary)
guide.fillRoundedRect(CGRect(x: 0, y: 308, width: pageWidth, height: 7), radius: 0, fill: blueAccent)

guide.fillRoundedRect(CGRect(x: marginX, y: 50, width: 326, height: 24), radius: 12, fill: blueAccent.withAlphaComponent(0.28), stroke: blueAccent, lineWidth: 0.8)
guide.drawText(
    "OFFICIAL BENCH & TECHNICIAN MANUAL  •  VERSION 3.2.0",
    in: CGRect(x: marginX + 12, y: 56, width: 304, height: 14),
    font: .systemFont(ofSize: 9, weight: .bold),
    color: .white
)

guide.drawText(
    "Yes Restore & Backup",
    in: CGRect(x: marginX, y: 98, width: contentWidth, height: 48),
    font: .systemFont(ofSize: 36, weight: .heavy),
    color: .white
)
guide.drawText(
    "Complete Enterprise Multi-Mac Refurbishing, DFU, TDM Imaging,\nRole-Based Access Control, QC Intake & Webhook Sync Guide",
    in: CGRect(x: marginX, y: 152, width: contentWidth, height: 48),
    font: .systemFont(ofSize: 13.5, weight: .medium),
    color: NSColor(calibratedRed: 0.80, green: 0.89, blue: 1.0, alpha: 1.0),
    lineSpacing: 4.0
)

let coverBadges: [(String, NSColor)] = [
    ("Universal macOS (arm64 + x86_64)", blueAccent),
    ("Intel TDM & Recovery (47 Models)", tealAccent),
    ("Intel T2 BridgeOS DFU (16 Models)", amberAccent),
    ("Apple Silicon M1–M5 DFU (50 Models)", greenAccent)
]
var bx = marginX
var by: CGFloat = 224
for (idx, item) in coverBadges.enumerated() {
    let w: CGFloat = 248
    guide.fillRoundedRect(CGRect(x: bx, y: by, width: w, height: 26), radius: 6, fill: item.1.withAlphaComponent(0.22), stroke: item.1.withAlphaComponent(0.75), lineWidth: 0.8)
    guide.drawText(item.0, in: CGRect(x: bx + 10, y: by + 6, width: w - 20, height: 14), font: .systemFont(ofSize: 9.2, weight: .semibold), color: .white)
    if idx % 2 == 0 {
        bx += w + 24
    } else {
        bx = marginX
        by += 34
    }
}

guide.cursorY = 334
guide.subHeading("What's New in v3.2.0", color: blueAccent)
guide.bulletList([
    ("Millisecond Forensic DFU Console & Host Conflict Guard:", "Unredacted 4-layer millisecond .forensic.log capture (cfgutil, AMRestore host.log, DeviceService/AMPDevices/usbmuxd/USB-kernel unified stream, and anri* byte telemetry), 25,000-line batched viewer with filters & Passive Finder Capture, deep Hardware vs. Firmware Fault Analyzer (NAND/SEP/Power/TSS/Host OS), and reversible Apple Configurator / Finder conflict guards."),
    ("Smart (!) Exclamation-Mark Recovery Rescue Engine:", "USB CPID/BDID/SRTG hardware probing + BuildManifest.plist BuildIdentities matching, dynamic per-model MESU/CDN catalog lookup, Host macOS compatibility preflight, hard IPSW mismatch gate with 1-click download, and 5-stage guided VDM -> True DFU -> Revive/Restore -> Re-enumeration rescue pipeline."),
    ("Non-Disruptive Panic Log Eraser Popup (⌘⇧P):", "Instant toolbar/menu popup accessible from any tab without interrupting ongoing restores, backups, or downloads. Automatically locks busy/FileVault-locked/protected drives and supports parallel multi-drive Scan & Erase with Auto-Eject."),
    ("Full-App 94-Fix Security, Concurrency & Reliability Overhaul:", "Zero-Prompt ERE & atomic exit-code hardening, C-04 df -P Host boot-disk guard, C-08 FileVault word-boundary detection, C-09/C-10 hardened HTTPS/SHA-256 updater & rollback, C-11 strict post-flash diagnosis guard, C-12 OOBE subprocess cancellation, C-13 fail-closed RBAC, and FIFO job queueing.")
], bulletColor: blueAccent, spacingAfter: 8)

guide.fillRoundedRect(CGRect(x: marginX, y: 696, width: contentWidth, height: 60), radius: 8, fill: cardBG, stroke: cardBorder, lineWidth: 1)
guide.drawText("Developed by Muhammad Muzammal Ashraf", in: CGRect(x: marginX + 16, y: 706, width: contentWidth - 32, height: 16), font: .systemFont(ofSize: 11, weight: .bold), color: navyPrimary)
guide.drawText("Repository & Auto-Updates: https://github.com/mpabutt2014/Yes-Restore-and-Backup", in: CGRect(x: marginX + 16, y: 724, width: contentWidth - 32, height: 14), font: .systemFont(ofSize: 9.0, weight: .medium), color: blueAccent)
guide.drawText("Minimum Host OS: macOS 14.0 Sonoma or newer (Apple Silicon & Intel Hosts supported)", in: CGRect(x: marginX + 16, y: 739, width: contentWidth - 32, height: 14), font: .systemFont(ofSize: 8.6, weight: .regular), color: inkMuted)

guide.endPage()

// ===================== PAGE 2: ARCHITECTURE, DUAL WORKSPACE & PERMISSIONS =====================
guide.beginPage(sectionTag: "Section 1 — Setup, Workspaces & Permanent Permissions")
guide.sectionHeading("1.", "Bench Setup, Bench Health Strip & Permanent Full Disk Access", subtitle: "Prepare any Host Mac for zero-friction, passwordless, update-safe bench operations.")

guide.subHeading("1.1 Dual Workspace Architecture (Host SSD + External Imaging Drive)")
guide.paragraph("Yes Restore & Backup operates seamlessly with both a local Host Mac workspace (~/YesRestoreBackup) and an external portable imaging SSD (e.g., /Volumes/os). Switch between libraries anytime from the Dashboard or Settings, or use the two-way Library Sync engine to mirror DMG images, IPSW firmware, and restore_history.csv audit logs with automatic SHA-256 verification.")

guide.table(
    headers: ["Folder", "Contents & Purpose"],
    rows: [
        ["imgs/", "Master macOS restore .dmg images (ULFO/UDZO) + optional .json manifests & .sha256 sidecars."],
        ["ipsw/", "Signed Apple Silicon (M1–M5) macOS .ipsw & Intel T2 BridgeOS .ipsw firmware archives."],
        ["installers/", "Official Apple Install macOS *.app bundles & InstallAssistant.pkg files for USB/Drive creation."],
        ["logs/", "restore_history.csv (master technician audit log) + logs/jobs/ archived per-run console transcripts."],
        ["macdeploy", "Deployed Recovery Environment CLI launcher (works offline inside macOS Recovery Terminal)."]
    ],
    colRatios: [0.22, 0.78]
)

guide.subHeading("1.2 Live Bench Health Strip & Permanent Full Disk Access")
guide.paragraph("The persistent Bench Health Strip summarizes Host SSD free space (>= 60 GB recommended for IPSW extraction), Permanent Full Disk Access, Zero-Prompt status, and active restore slots at a glance. Ad-hoc signed macOS apps change their CDHash on every update, causing macOS TCC to revoke Full Disk Access — Yes Restore & Backup v3.2.0 solves this permanently at zero cost:")
guide.bulletList([
    ("1-Click Auto-Fix & Lock Across Updates:", "Open Permissions -> Permanent Full Disk Access and click Auto-Fix & Lock Across Updates. The app creates a trusted local signing certificate ('Yes Restore & Backup Bench Signer') in /Library/Keychains/System.keychain, signs the bundle with a CDHash-free Designated Requirement anchored to that certificate's SHA-1 fingerprint, and clears stale TCC rows."),
    ("Automatic Update Re-Signing:", "Whenever the built-in Auto Updater downloads a new GitHub release, it automatically re-signs the incoming .app with your local Bench Signer (passwordless if Zero-Prompt Access is enabled, or inside the updater's single elevated swap) so macOS preserves Full Disk Access forever."),
    ("Enterprise MDM Export (.mobileconfig):", "Fleet administrators can click Export MDM (.mobileconfig) to generate a validated PPPC configuration profile granting Full Disk Access & Removable Volumes across managed Jamf/Kandji/Mosyle benches.")
], bulletColor: greenAccent)

guide.calloutBox(
    title: "Zero-Prompt Bench Mode V3 (Eliminate Repeated Admin Password Prompts)",
    body: "Enable or 1-click upgrade Zero-Prompt Admin Access (V3) in Permissions once per Host Mac. It installs a root-owned, codesign-verified runner (/Library/PrivilegedHelperTools/com.muzammal.yes-restore-backup.runner) with automatic exit-126 fallback so parallel TDM restores, Content Cache Bench Presets, ASR backups, and update re-signing run cleanly without repeated dialogs.",
    accent: blueAccent
)
guide.endPage()

// ===================== PAGE 3: LOGIN GATE, RBAC & MULTI-BENCH SYNC =====================
guide.beginPage(sectionTag: "Section 2 — Authentication, RBAC & Multi-Bench User Sync")
guide.sectionHeading("2.", "Mandatory Login Gate, RBAC & Encrypted User Roster Sync", subtitle: "Strict Admin vs. Standard Technician separation with instant multi-bench onboarding.")

guide.subHeading("2.1 First-Launch Admin Setup & Role Permissions")
guide.paragraph("Every launch starts at the Login Gate. On first install, sign in with the seeded default Admin account (admin / admin123) and immediately set a strong permanent Admin password (minimum 8 characters, mixed complexity). Passwords use per-user PBKDF2-HMAC-SHA512 (100,000 iterations) and the local user store is sealed with a macOS Keychain HMAC-SHA256 signature. Standard Technicians receive a focused 5-screen bench workspace:")

guide.table(
    headers: ["Capability / Workspace Section", "Administrator", "Standard User"],
    rows: [
        ["Dashboard, Intel TDM Restore, Intel T2 DFU, Apple Silicon DFU", "Full Access", "Full Access (Safe Defaults)"],
        ["Restore Images Library (Browse & Select Verified DMGs/IPSWs)", "Full Access (via Hub)", "Full Access (5th Screen)"],
        ["Clear Data (OOBE / Sysprep) & Internet Recovery Rescue (⇧⌘R)", "Full Access", "Full Access"],
        ["Fast Barcode Serial Entry (⌘B) & Change My Password", "Allowed", "Allowed Anytime"],
        ["Audit History, Technician Analytics, PDF QC & QR Stickers", "Full Access", "Locked (Admin Only)"],
        ["Live Console Output & Host OS Content Cache", "Full Access", "Locked (Admin Only)"],
        ["Backup & Images Hub, Master Drive Builder, Model Rules, Settings", "Full Access", "Locked (Admin Only)"],
        ["Kernel Panic Log Eraser (TDM + OOBE SSH)", "Full Access", "Off by Default (Grantable)"],
        ["Granular Custom Functions (18 Toggles / 4 Presets)", "Configures in ⌘8", "Per-User Delegatable"],
        ["User Management & Encrypted .yesusers Roster Sync", "Full Access (Admin Only)", "Strictly Admin Only"]
    ],
    colRatios: [0.54, 0.22, 0.24]
)

guide.subHeading("2.2 Self-Service Password Changes & Session Safety")
guide.bulletList([
    ("Change My Password:", "Both Standard Users and Admins can click the key icon next to their signed-in badge in the bottom-left sidebar at any time to change their own password."),
    ("Non-Disruptive Sign-Out (⇧⌘L):", "Pressing ⇧⌘L or clicking Sign Out returns immediately to the Login Gate for shift handoff without cancelling or interrupting any active TDM, DFU, or Backup jobs running in the background."),
    ("Shift-Safe Operator Attribution & My Shift Today (F1):", "Every job pins ownerUsername at launch (preserving attribution across shift handoffs) into restore_history.csv, webhooks, QC PDFs, and QR stickers. Standard Users can view My Shift Today to reprint their own QC/QR labels.")
], bulletColor: tealAccent)

guide.subHeading("2.3 Multi-Bench Encrypted Roster Transfer (.yesusers)")
guide.bulletList([
    ("Export on Bench A:", "Open User Management -> Bench Sync -> Export Encrypted Roster (.yesusers)... and enter a transfer passphrase. The entire roster is encrypted with PBKDF2-HMAC-SHA512 + AES-256-GCM."),
    ("Import on Bench B:", "Copy the .yesusers file via AirDrop or your imaging SSD and choose Import Roster (.yesusers)... in Merge or Replace mode. Bench B decrypts and re-seals every account under its local Keychain HMAC key immediately.")
], bulletColor: blueAccent)
guide.endPage()

// ===================== PAGE 4: INTEL TDM RESTORE, QC SNAPSHOT & SAFE-TO-UNPLUG =====================
guide.beginPage(sectionTag: "Section 3 — Intel TDM, QC Intake Snapshot & Safe-to-Unplug")
guide.sectionHeading("3.", "Parallel Intel TDM, Port Slot Cards & Safe-to-Unplug Overlay", subtitle: "Restore 1–4 Intel Macs (2013–2020) concurrently with QC intake capture and live telemetry.")

guide.subHeading("3.1 Connecting Intel Macs, Hardware QC Intake Snapshot & Clear Data")
guide.bulletList([
    ("Boot Target Mac & Port Slot Cards:", "Power on the target Intel Mac while holding T until the Thunderbolt/USB-C icon appears. Each connected disk renders as a dedicated Port Slot Card showing model, negotiated bus speed, capacity, and FileVault status."),
    ("Hardware Intake Scorecard & Bench Port Naming (F3, F5):", "Assign persistent physical bench port/cable labels to Port Slot Cards, auto-capture IOKit/SMART/link telemetry, and record cosmetic Grade A/B/C plus Keyboard, Display, Ports, MDM, and Activation Lock checks directly into audit logs and QC PDFs."),
    ("Zero-⊘ Guard & APFS EFI Jumpstart:", "Automatically picks the highest compatible Intel macOS image (preventing Prohibitory Sign ⊘ errors) and runs bundled Universal yes-apfs-efi-embed + bless --noapfsdriver so 2013–2017 Non-T2 Intel Macs never show a flashing '?' folder."),
    ("Clear Data (OOBE 'Hello' Screen) & Locked FileVault:", "Use Clear Data to wipe user accounts and reset a restored Mac to the 'Hello' screen without re-imaging macOS, or enable Complete Security Erase for FileVault-locked SSDs.")
], bulletColor: blueAccent)

guide.subHeading("3.2 Live Transfer Speed (MB/s) & Slow USB-2.0 Cable Warning")
guide.calloutBox(
    title: "Instant Slow USB-2.0 Cable Detection (480 Mb/s Warning)",
    body: "Using native IOKit USB & Thunderbolt link inspection, each Port Slot Card displays the drive's negotiated link speed (e.g., THUNDERBOLT 40 Gb/s or USB 3.2 10 Gb/s). If a charge-only or USB-2.0 cable (480 Mb/s) is plugged in, an amber SLOW CABLE warning immediately alerts the technician before starting a slow restore.",
    accent: amberAccent
)

guide.subHeading("3.3 Simultaneous Multi-Mac Bench & Safe-to-Unplug Overlay")
guide.bulletList([
    ("Simultaneous Cross-Mode Execution:", "Run Intel TDM restores, Intel T2 DFU restores, Apple Silicon DFU restores, and ASR backups at the same time — monitored uniformly in Port Slot Cards and the top Active Operations Strip."),
    ("Safe-to-Unplug Completion Overlay:", "The instant a Mac finishes and cleanly ejects, a high-contrast green Safe-to-Unplug overlay and top-bar chip confirm the device name, slot, and completion status so technicians never pull the wrong cable."),
    ("Spoken Voice & Chime Alerts:", "Announces finished units aloud ('MacBook Pro 16 complete, ready to unplug') alongside audible chimes, toggleable directly from the top completion bar or Settings.")
], bulletColor: greenAccent)
guide.endPage()

// ===================== PAGE 5: INTEL T2 DFU, APPLE SILICON M1-M5 DFU & INTERNET RECOVERY RESCUE =====================
guide.beginPage(sectionTag: "Section 4 — Intel T2 DFU, Apple Silicon (M1–M5) & Rescue")
guide.sectionHeading("4.", "Intel T2 DFU, Apple Silicon (M1–M5) & Internet Recovery Rescue", subtitle: "Strictly isolated DFU engines, 1-click USB-PD VDM control, and guided ⇧⌘R Rescue.")

guide.subHeading("4.1 Intel T2 Security Chip DFU (16 Models, 2018–2020)")
guide.bulletList([
    ("Built-In BridgeOS Auto-Firmware Engine:", "Checks Apple's official BridgeOS feed, caches signed BridgeOS IPSWs in <Drive>/ipsw/, and reuses them offline across benches."),
    ("Native USB CPID:0x8012 / BDID Hardware Probe:", "Identifies exact Intel T2 Mac models (e.g., A2141, A2179, A2251, A2289) even on completely bricked or blank-SSD machines."),
    ("Two-Stage T2→TDM Unified Tickets & ECID↔Serial Pairing (F2):", "Guides T2 DFU entry or triggers 1-Click VDM, pairs each T2 ECID to its chassis serial in ecid_serial_map.json, hands off the model to TDM Restore, and joins both stages into a 1-page Combined QC Certificate PDF.")
], bulletColor: amberAccent)

guide.subHeading("4.2 Apple Silicon (M1, M2, M3, M4 & M5 Readiness — 50 Models)")
guide.bulletList([
    ("Parallel DFU Restore & Revive (cfgutil):", "Flashes signed macOS IPSW firmware onto 1–4 M-Series Macs in parallel with live AMRestore step parsing — eliminating 49% apparent stalls via unified log and ANRI bulk transfer telemetry."),
    ("Built-In 1-Click USB-PD VDM & 4-Layer '!' Rescue:", "Put supported M-Series Macs into DFU mode or force-restart them over USB-PD via yes-vdm-helper, and rescue Macs stuck in '!' iBoot Recovery using exact Apple 120694 DFU port guides."),
    ("Clean User Data (OOBE) & Overhauled No-DFU Content Cache:", "Includes structured OOBE inspection with Cancel support, plus the overhauled Host OS Content Cache (1-click USB-C/Bench Preset, com.apple.nat & locator checks, live MB/s + Bandwidth Saved %, and Standard User read-only status).")
], bulletColor: greenAccent)

guide.subHeading("4.3 Guided Internet Recovery Rescue Wizard (⇧⌘R)")
guide.paragraph("Available to both Standard Users and Admins via Bench -> Internet Recovery Rescue (⇧⌘R) or directly from Intel TDM / T2 DFU views. Provides a step-by-step recovery & fallback rescue checklist for stubborn Intel/T2 units needing Option-Command-R (⌥⌘R) firmware/OS recovery or APFS EFI jumpstart repair.")

guide.calloutBox(
    title: "Technical Note on USB Speed During DFU Mode",
    body: "Apple Silicon and Intel T2 Macs legitimately enumerate over USB 2.0 (480 Mb/s) during Stage 1 DFU Boot ROM before transitioning to high-speed Recovery/ANRI bulk transfer. Slow USB-2.0 Cable warnings are intentionally scoped to Target Disk Mode storage volumes to guarantee zero false positives on DFU benches.",
    accent: tealAccent
)
guide.endPage()

// ===================== PAGE 6: BARCODE SCANNING, AUDIT ANALYTICS, QR STICKERS & WEBHOOKS =====================
guide.beginPage(sectionTag: "Section 5 — Barcode Entry, Audit Analytics, QR Stickers & Webhooks")
guide.sectionHeading("5.", "Barcode Scanning (⌘B), Admin Audit Analytics & Webhook Sync", subtitle: "End-to-end shop-floor traceability from intake scan to thermal QR sticker and live ERP webhook.")

guide.subHeading("5.1 Fast Barcode Serial Entry (⌘B)")
guide.paragraph("Press ⌘B from anywhere in the app to open the Fast Barcode Serial Entry sheet. Works with any USB HID or Bluetooth 1D/2D barcode scanner:")
guide.bulletList([
    ("Automatic Apple Box Prefix Stripping:", "Scanning an Apple retail box barcode like SC02ZK123MD6R automatically strips the leading 'S', uppercases and cleans whitespace, yielding C02ZK123MD6R."),
    ("Live Context Routing:", "In Target Disk Restore, scanning populates the target's QC serial and instantly decodes Intel 12-char EEEE model codes. In Audit History (Admin), scanning jumps straight to that unit's complete restore record.")
], bulletColor: blueAccent)

guide.subHeading("5.2 Admin Audit Analytics, PDF QC Certificates & Thermal QR Stickers")
guide.bulletList([
    ("Per-Technician KPI Strip (Admin Only):", "Audit History displays clickable per-technician metrics (e.g., @alex_tech • 14 today / 128 total • 98% pass), mode/status/date filters, and filtered CSV export."),
    ("PDF QC Certificates & Silent Direct Thermal QR Printing (F1):", "Export 1-page Letter QC Certificates (or Two-Stage Combined T2+TDM QC PDFs) and print exact 162 × 90 pt vector QR stickers silently to your configured Dymo / Zebra / Rollo thermal printer.")
], bulletColor: tealAccent)

guide.table(
    headers: ["Sticker Field", "Printed Content"],
    rows: [
        ["Header Pill", "YES RESTORE & BACKUP  •  PASS / FAIL badge"],
        ["Machine Info", "Serial Number (bold monospace), Model Identifier, Restored macOS Label"],
        ["Audit Trail", "Operator (@username), Restore Date & Mode"],
        ["Scannable QR Code", "YESRB|SN=<serial>|MODEL=<id>|OS=<os>|STATUS=<status>|TECH=<op>|DATE=<date>"]
    ],
    colRatios: [0.26, 0.74]
)

guide.subHeading("5.3 Completion Webhook Sync & Offline Retry Outbox (F4)")
guide.paragraph("Admins can configure an HTTPS Completion Webhook URL and Bearer token in Settings to POST structured JSON completion payloads (including Hardware Intake Scorecard & Operator) to your ERP/RMA system. Failed or offline deliveries queue automatically in logs/webhook_outbox.jsonl for automatic or 1-click manual retry.")
guide.endPage()

// ===================== PAGE 7: BACKUP, MASTER DRIVE BUILDER & RECOVERY CLI =====================
guide.beginPage(sectionTag: "Section 6 — Master Images, Multi-Boot Drives & Recovery CLI")
guide.sectionHeading("6.", "Backup Hub, Master Drive Builder & Offline Recovery CLI", subtitle: "Capture clean golden images, build multi-OS installer drives, and restore offline in macOS Recovery.")

guide.subHeading("6.1 Backup, Master Images & Official Installers Hub (Admin)")
guide.bulletList([
    ("ASR Golden Image Capture:", "Capture any external macOS volume into a compressed ULFO or UDZO master .dmg with automatic Clean OOBE ('Hello' Screen) preparation, APFS EFI embedding, and ASR scan-for-restore verification."),
    ("Golden Image Coverage & IPSW Signing Matrix (F6):", "Cross-references all 47 Intel TDM, 16 Intel T2 DFU, and 50 Apple Silicon M1–M5 models against your local DMGs/IPSWs and live Apple signing feeds to spotlight missing or outdated images. Standard Users browse verified images read-only in Restore Images (⌘5)."),
    ("Automated Master Multi-Boot Bench Drive Builder:", "Partition and flash a single external SSD with multiple bootable macOS installers plus your portable Yes Restore & Backup.app and image library in one unattended pass.")
], bulletColor: blueAccent)

guide.subHeading("6.2 Standalone Offline macOS Recovery Environment CLI")
guide.paragraph("Click Deploy to External SSD in Dashboard or Settings to copy Yes Restore & Backup.app and the /Volumes/<Drive>/macdeploy launcher onto your bench SSD. Boot any Intel Mac into macOS Recovery (⌘R), open Utilities -> Terminal, and run:")
guide.codeBlock([
    "# Interactive Recovery Menu (auto-falls back to Pure Bash 3.2 in legacy Recovery)",
    "/Volumes/os/macdeploy",
    "",
    "# Non-interactive Auto-Restore (auto-detects Intel model & picks highest safe OS)",
    "/Volumes/os/macdeploy restore --yes",
    "",
    "# Host TDM Restore with Locked-Erase + Strict SHA-256 Verification",
    "sudo /Volumes/os/macdeploy tdm --disk /dev/disk4 --model MacBookPro16,1 --force-erase-locked --verify --yes",
    "",
    "# 5-Second Intel APFS EFI Jumpstart Boot Repair (fixes '?' flashing folder)",
    "sudo /Volumes/os/macdeploy repair-intel-boot --disk /dev/disk4 --yes",
    "",
    "# Clean User Data & Reset TDM Mac to 'Hello' Screen (keeps macOS intact)",
    "sudo /Volumes/os/macdeploy sysprep-target --disk /dev/disk4 --yes"
])
guide.endPage()

// ===================== PAGE 8: SAFETY GUARDRAILS, SHORTCUTS & TROUBLESHOOTING =====================
guide.beginPage(sectionTag: "Section 7 — Safety Guardrails, Shortcuts & Troubleshooting")
guide.sectionHeading("7.", "Safety Guardrails, Keyboard Shortcuts & Quick Reference", subtitle: "Multi-layer protection for your Host MacBook and fast answers for bench issues.")

guide.subHeading("7.1 Built-In Multi-Layer Safety Protections")
guide.bulletList([
    ("Host MacBook Hard Isolation:", "Your Host Mac's internal/boot SSD, serial number, Board-ID, and local IP addresses (127.0.0.1, ::1, LAN IPs) are permanently hidden and hard-blocked from every Restore, Erase, Clear Data, Backup, and Remote OOBE action."),
    ("Imaging Drive Write-Protection:", "The active external imaging drive holding your imgs/ library is automatically locked against accidental erase or TDM targeting."),
    ("Dry-Run Safe Simulation & Sleep Prevention:", "Admins can toggle Dry-Run Mode in Settings to simulate commands without touching disks; IOPMAssertion sleep protection keeps the Host Mac awake automatically whenever any job is active.")
], bulletColor: greenAccent)

guide.subHeading("7.2 Bench Keyboard Shortcuts")
guide.table(
    headers: ["Shortcut", "Action"],
    rows: [
        ["⌘1 – ⌘4", "Switch to Dashboard (⌘1), Intel TDM (⌘2), Intel T2 DFU (⌘3), Apple Silicon DFU (⌘4)"],
        ["⌘5", "Restore Images Library (Standard User)  •  Backup & Images Hub (Admin)"],
        ["⌘6 – ⌘8", "Model Rules (⌘6), Audit History (⌘7), User Management (⌘8) — Admin Only"],
        ["⌘B", "Open Fast Barcode Serial Entry sheet (auto-strips Apple 'S' prefix)"],
        ["⇧⌘R", "Open Internet Recovery Rescue Wizard"],
        ["⌘R", "Refresh connected disks, DFU devices, images, and preflight checks"],
        ["⇧⌘L", "Log Out current user (non-disruptive — active background jobs continue)"]
    ],
    colRatios: [0.22, 0.78]
)

guide.subHeading("7.3 Quick Troubleshooting Reference")
guide.table(
    headers: ["Symptom", "Recommended Fix"],
    rows: [
        ["FDA prompts reappear after app update", "Open Permissions -> Permanent Full Disk Access -> click Auto-Fix & Lock Across Updates once, grant FDA once, and relaunch."],
        ["Slow TDM restore (~35 MB/s)", "Check for the amber SLOW CABLE (USB 2.0 480 Mb/s) badge on the Port Slot Card and swap to a Thunderbolt 3/4 or USB-3.2 10 Gb/s cable."],
        ["2013–2017 Intel Mac shows '?' folder", "Connect in TDM and click Repair Intel Boot (apfs.efi) in Target Disk Restore (~5 seconds)."],
        ["M-Series / T2 DFU stalls around 49%", "Normal during ANRI bulk transfer — wait for the Safe-to-Unplug overlay before disconnecting."],
        ["Blank Intel T2 Mac model unknown", "Click Probe Blank T2 via USB, scan the chassis barcode (⌘B), or launch Internet Recovery Rescue (⇧⌘R)."]
    ],
    colRatios: [0.34, 0.66]
)

guide.endPage()

// MARK: - Save PDF

let outPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "docs/Yes_Restore_and_Backup_User_Guide.pdf"
let outURL = URL(fileURLWithPath: outPath)
try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
try guide.finish(to: outURL)

if let doc = PDFDocument(url: outURL) {
    let attrs = try FileManager.default.attributesOfItem(atPath: outURL.path)
    let bytes = (attrs[.size] as? Int) ?? 0
    print("Generated \(outURL.path) — \(doc.pageCount) pages (\(bytes) bytes)")
}
