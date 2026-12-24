#!/usr/bin/env swift
//
//  generate_user_guide.swift
//  Yes Restore & Backup — Official User & Technician Guide PDF Generator (v2.9.0)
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
                "Yes Restore & Backup • v2.9.0",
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
            font: .systemFont(ofSize: 11.6, weight: .bold),
            color: color
        )
        cursorY += h + 4
    }

    func paragraph(_ text: String, spacingAfter: CGFloat = 8) {
        let h = drawText(
            text,
            in: CGRect(x: marginX, y: cursorY, width: contentWidth, height: 16),
            font: .systemFont(ofSize: 9.4, weight: .regular),
            color: inkDark,
            lineSpacing: 2.6
        )
        cursorY += h + spacingAfter
    }

    func bulletList(_ items: [(bold: String, body: String)], bulletColor: NSColor = blueAccent, spacingAfter: CGFloat = 8) {
        for item in items {
            let full = NSMutableAttributedString()
            let style = NSMutableParagraphStyle()
            style.lineSpacing = 2.4
            full.append(NSAttributedString(string: "• ", attributes: [
                .font: NSFont.systemFont(ofSize: 10, weight: .bold),
                .foregroundColor: bulletColor,
                .paragraphStyle: style
            ]))
            if !item.bold.isEmpty {
                full.append(NSAttributedString(string: item.bold + " ", attributes: [
                    .font: NSFont.systemFont(ofSize: 9.2, weight: .semibold),
                    .foregroundColor: inkDark,
                    .paragraphStyle: style
                ]))
            }
            full.append(NSAttributedString(string: item.body, attributes: [
                .font: NSFont.systemFont(ofSize: 9.2, weight: .regular),
                .foregroundColor: inkDark,
                .paragraphStyle: style
            ]))
            let h = exactHeight(of: full, width: contentWidth - 10)
            full.draw(with: CGRect(x: marginX + 6, y: cursorY, width: contentWidth - 10, height: h + 6), options: [.usesLineFragmentOrigin, .usesFontLeading])
            cursorY += h + 4
        }
        cursorY += spacingAfter
    }

    func calloutBox(title: String, body: String, accent: NSColor, spacingAfter: CGFloat = 10) {
        let innerW = contentWidth - 28
        let titleH = measureText(title, width: innerW, font: .systemFont(ofSize: 9.8, weight: .bold))
        let bodyH = measureText(body, width: innerW, font: .systemFont(ofSize: 9.0, weight: .regular), lineSpacing: 2.4)
        let boxH = titleH + bodyH + 18

        let rect = CGRect(x: marginX, y: cursorY, width: contentWidth, height: boxH)
        fillRoundedRect(rect, radius: 6, fill: accent.withAlphaComponent(0.07), stroke: accent.withAlphaComponent(0.32), lineWidth: 0.9)
        fillRoundedRect(CGRect(x: marginX, y: cursorY, width: 4, height: boxH), radius: 2, fill: accent)

        drawText(title, in: CGRect(x: marginX + 14, y: cursorY + 8, width: innerW, height: titleH), font: .systemFont(ofSize: 9.8, weight: .bold), color: accent)
        drawText(body, in: CGRect(x: marginX + 14, y: cursorY + 10 + titleH, width: innerW, height: bodyH), font: .systemFont(ofSize: 9.0, weight: .regular), color: inkDark, lineSpacing: 2.4)
        cursorY += boxH + spacingAfter
    }

    func codeBlock(_ lines: [String], spacingAfter: CGFloat = 10) {
        let text = lines.joined(separator: "\n")
        let innerW = contentWidth - 22
        let font = NSFont.monospacedSystemFont(ofSize: 8.2, weight: .regular)
        let h = measureText(text, width: innerW, font: font, lineSpacing: 2.2)
        let boxH = h + 16
        fillRoundedRect(CGRect(x: marginX, y: cursorY, width: contentWidth, height: boxH), radius: 6, fill: NSColor(calibratedRed: 0.11, green: 0.13, blue: 0.18, alpha: 1.0))
        drawText(text, in: CGRect(x: marginX + 11, y: cursorY + 8, width: innerW, height: h), font: font, color: NSColor(calibratedRed: 0.88, green: 0.94, blue: 1.0, alpha: 1.0), lineSpacing: 2.2)
        cursorY += boxH + spacingAfter
    }

    func table(headers: [String], rows: [[String]], colRatios: [CGFloat], spacingAfter: CGFloat = 10) {
        let widths = colRatios.map { $0 * contentWidth }
        let headerH: CGFloat = 22
        fillRoundedRect(CGRect(x: marginX, y: cursorY, width: contentWidth, height: headerH), radius: 4, fill: navyPrimary)

        var x = marginX
        for (i, h) in headers.enumerated() {
            drawText(h, in: CGRect(x: x + 7, y: cursorY + 5, width: widths[i] - 14, height: 14), font: .systemFont(ofSize: 8.6, weight: .bold), color: .white)
            x += widths[i]
        }
        cursorY += headerH

        for (rIdx, row) in rows.enumerated() {
            var maxRowH: CGFloat = 15
            for (cIdx, cell) in row.enumerated() {
                let f = cIdx == 0 ? NSFont.systemFont(ofSize: 8.5, weight: .semibold) : NSFont.systemFont(ofSize: 8.4, weight: .regular)
                let h = measureText(cell, width: widths[cIdx] - 14, font: f, lineSpacing: 1.8)
                if h > maxRowH { maxRowH = h }
            }
            let rowH = maxRowH + 8
            let bg = rIdx % 2 == 0 ? cardBG : NSColor.white
            fillRoundedRect(CGRect(x: marginX, y: cursorY, width: contentWidth, height: rowH), radius: 0, fill: bg, stroke: cardBorder, lineWidth: 0.5)

            var cx = marginX
            for (cIdx, cell) in row.enumerated() {
                let f = cIdx == 0 ? NSFont.systemFont(ofSize: 8.5, weight: .semibold) : NSFont.systemFont(ofSize: 8.4, weight: .regular)
                let c = cIdx == 0 ? navyPrimary : inkDark
                drawText(cell, in: CGRect(x: cx + 7, y: cursorY + 4, width: widths[cIdx] - 14, height: maxRowH), font: f, color: c, lineSpacing: 1.8)
                cx += widths[cIdx]
            }
            cursorY += rowH
        }
        cursorY += spacingAfter
    }
}

// MARK: - Build 8-Page Guide

let guide = GuideBuilder()

// ===================== PAGE 1: COVER =====================
guide.beginPage(isCover: true)

guide.fillRoundedRect(CGRect(x: 0, y: 0, width: pageWidth, height: 315), radius: 0, fill: navyPrimary)
guide.fillRoundedRect(CGRect(x: 0, y: 308, width: pageWidth, height: 7), radius: 0, fill: blueAccent)

guide.fillRoundedRect(CGRect(x: marginX, y: 50, width: 320, height: 24), radius: 12, fill: blueAccent.withAlphaComponent(0.28), stroke: blueAccent, lineWidth: 0.8)
guide.drawText(
    "OFFICIAL BENCH & TECHNICIAN MANUAL  •  VERSION 2.9.0",
    in: CGRect(x: marginX + 12, y: 56, width: 300, height: 14),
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
    "Complete Enterprise Multi-Mac Refurbishing, DFU, TDM Imaging,\nRole-Based Access Control & Quality Certification Guide",
    in: CGRect(x: marginX, y: 152, width: contentWidth, height: 48),
    font: .systemFont(ofSize: 13.5, weight: .medium),
    color: NSColor(calibratedRed: 0.80, green: 0.89, blue: 1.0, alpha: 1.0),
    lineSpacing: 4.0
)

let coverBadges: [(String, NSColor)] = [
    ("Universal macOS (arm64 + x86_64)", blueAccent),
    ("Intel TDM & Recovery (44+ Models)", tealAccent),
    ("Intel T2 BridgeOS DFU (16 Models)", amberAccent),
    ("Apple Silicon M1–M4 DFU (47+ Models)", greenAccent)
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

guide.cursorY = 338
guide.subHeading("What's New in v2.8.0 – v2.9.0", color: blueAccent)
guide.bulletList([
    ("Permanent Full Disk Access (Free Local Bench Signer):", "1-click automated local code-signing authority locks macOS Full Disk Access permanently across every app update with zero Apple Developer fee and zero manual re-granting."),
    ("Mandatory Login Gate & RBAC User Management:", "Admin and Standard Technician roles with PBKDF2-HMAC-SHA512 password hashing, Keychain HMAC tamper detection, self-service password change, and AES-GCM encrypted bench roster sync (.yesusers)."),
    ("Simultaneous Multi-Mac Operations & Ready-to-Unplug Alerts:", "Run Intel TDM restores, Intel T2 DFU, Apple Silicon M-Series DFU, and ASR backups concurrently. Spoken voice and chime alerts plus a green Ready-to-Unplug banner announce every finished Mac."),
    ("Live MB/s Transfer Speed & Slow USB-2.0 Cable Warning:", "Native IOKit link-speed inspection flags 480 Mb/s USB-2.0 cables in amber on TDM drives and displays live MB/s throughput on active restore and backup cards."),
    ("Barcode Serial Fast-Entry (⌘B) & Thermal 2.25\"×1.25\" QR Stickers:", "USB/Bluetooth barcode scanners auto-strip Apple retail 'S' prefixes, decode Intel Mac models automatically, and print thermal QC QR stickers directly from Audit History.")
], bulletColor: blueAccent, spacingAfter: 10)

guide.fillRoundedRect(CGRect(x: marginX, y: 694, width: contentWidth, height: 62), radius: 8, fill: cardBG, stroke: cardBorder, lineWidth: 1)
guide.drawText("Developed by Muhammad Muzammal Ashraf", in: CGRect(x: marginX + 16, y: 705, width: contentWidth - 32, height: 16), font: .systemFont(ofSize: 11, weight: .bold), color: navyPrimary)
guide.drawText("Repository & Auto-Updates: https://github.com/mpabutt2014/Yes-Restore-and-Backup", in: CGRect(x: marginX + 16, y: 723, width: contentWidth - 32, height: 14), font: .systemFont(ofSize: 9.0, weight: .medium), color: blueAccent)
guide.drawText("Minimum Host OS: macOS 14.0 Sonoma or newer (Apple Silicon & Intel Hosts supported)", in: CGRect(x: marginX + 16, y: 738, width: contentWidth - 32, height: 14), font: .systemFont(ofSize: 8.6, weight: .regular), color: inkMuted)

guide.endPage()

// ===================== PAGE 2: ARCHITECTURE, DUAL WORKSPACE & PERMISSIONS =====================
guide.beginPage(sectionTag: "Section 1 — Setup, Workspaces & Permanent Permissions")
guide.sectionHeading("1.", "Bench Setup, Dual Workspace & Permanent Full Disk Access", subtitle: "Prepare any Host Mac for zero-friction, passwordless, update-safe bench operations.")

guide.subHeading("1.1 Dual Workspace Architecture (Host SSD + External Imaging Drive)")
guide.paragraph("Yes Restore & Backup operates seamlessly with both a local Host Mac workspace (~/YesRestoreBackup) and an external portable imaging SSD (e.g., /Volumes/os). Switch between libraries anytime from the Dashboard or Settings, or use the two-way Library Sync engine to mirror DMG images, IPSW firmware, and restore_history.csv audit logs with automatic SHA-256 verification.")

guide.table(
    headers: ["Folder", "Contents & Purpose"],
    rows: [
        ["imgs/", "Master macOS restore .dmg images (ULFO/UDZO) + optional .json manifests & .sha256 sidecars."],
        ["ipsw/", "Signed Apple Silicon (M1–M4) macOS .ipsw & Intel T2 BridgeOS .ipsw firmware archives."],
        ["installers/", "Official Apple Install macOS *.app bundles & InstallAssistant.pkg files for USB/Drive creation."],
        ["logs/", "restore_history.csv (master technician audit log) + logs/jobs/ archived per-run console transcripts."],
        ["macdeploy", "Deployed Recovery Environment CLI launcher (works offline inside macOS Recovery Terminal)."]
    ],
    colRatios: [0.22, 0.78]
)

guide.subHeading("1.2 Automated Permanent Full Disk Access (Local Bench Signer)")
guide.paragraph("Ad-hoc signed macOS apps change their CDHash on every update, causing macOS TCC to silently revoke Full Disk Access after updating. Yes Restore & Backup v2.9.0 fixes this permanently at zero cost:")
guide.bulletList([
    ("1-Click Auto-Fix & Lock Across Updates:", "Open Permissions -> Permanent Full Disk Access and click Auto-Fix & Lock Across Updates. The app creates a trusted local signing certificate ('Yes Restore & Backup Bench Signer') in /Library/Keychains/System.keychain, signs the bundle with a CDHash-free Designated Requirement anchored to that certificate's SHA-1 fingerprint, and clears stale TCC rows."),
    ("Automatic Update Re-Signing:", "Whenever the built-in Auto Updater downloads a new GitHub release, it automatically re-signs the incoming .app with your local Bench Signer (passwordless if Zero-Prompt Access is enabled, or inside the updater's single elevated swap) so macOS preserves Full Disk Access forever."),
    ("Enterprise MDM Export (.mobileconfig):", "Fleet administrators can click Export MDM (.mobileconfig) to generate a validated PPPC configuration profile granting Full Disk Access & Removable Volumes across managed Jamf/Kandji/Mosyle benches.")
], bulletColor: greenAccent)

guide.calloutBox(
    title: "Zero-Prompt Bench Mode (Eliminate Repeated Admin Password Prompts)",
    body: "Enable Zero-Prompt Admin Access in Permissions once per Host Mac. It installs a root-owned, path-locked, codesign-verified runner (/usr/local/libexec/yes-restore-root-runner) so parallel TDM restores, ASR backups, APFS EFI repairs, and update re-signing execute instantly with zero macOS password dialogs.",
    accent: blueAccent
)
guide.endPage()

// ===================== PAGE 3: LOGIN GATE, RBAC & MULTI-BENCH SYNC =====================
guide.beginPage(sectionTag: "Section 2 — Authentication, RBAC & Multi-Bench User Sync")
guide.sectionHeading("2.", "Mandatory Login Gate, RBAC & Encrypted User Roster Sync", subtitle: "Accountability for every restored Mac with instant multi-bench technician onboarding.")

guide.subHeading("2.1 First-Launch Admin Setup & Role Permissions")
guide.paragraph("Every launch starts at the Login Gate. On first install, sign in with the seeded default Admin account (admin / admin123) and immediately set a strong permanent Admin password (minimum 8 characters, mixed complexity). All passwords are stored with per-user PBKDF2-HMAC-SHA512 (100,000 iterations) and the local user database is sealed with a macOS Keychain-backed HMAC-SHA256 signature to prevent tampering.")

guide.table(
    headers: ["Capability / Workspace Section", "Admin", "Standard Technician"],
    rows: [
        ["Dashboard, Intel TDM Restore, Intel T2 DFU, Apple Silicon DFU", "Full Access", "Full Access (Safe Defaults)"],
        ["Audit History, Technician Analytics, PDF QC & QR Stickers", "Full Access", "Full Access (View / Print)"],
        ["Self-Service Change My Password (Sidebar Key Icon)", "Allowed", "Allowed Anytime"],
        ["Backup & Images, Master Drive Builder, Model Rules, Settings", "Full Access", "Locked (Admin Only)"],
        ["Permissions Manager, Zero-Prompt Setup, App Updates", "Full Access", "Locked (Admin Only)"],
        ["User Management & Encrypted Bench Roster (.yesusers)", "Full CRUD + Sync", "Locked (Admin Only)"]
    ],
    colRatios: [0.54, 0.21, 0.25]
)

guide.subHeading("2.2 Self-Service Password Changes & Session Safety")
guide.bulletList([
    ("Change My Password:", "Both Standard Technicians and Admins can click the key icon next to their signed-in badge in the bottom-left sidebar at any time to change their own password."),
    ("Non-Disruptive Sign-Out:", "Clicking Sign Out returns immediately to the Login Gate for shift handoff without cancelling or interrupting any active TDM, DFU, or Backup jobs running in the background."),
    ("Automatic Operator Attribution:", "Every TDM restore, T2 DFU restore, M-Series DFU restore, and ASR backup automatically stamps Operator=<username> into restore_history.csv, QC Certificates, and thermal QR stickers.")
], bulletColor: tealAccent)

guide.subHeading("2.3 Multi-Bench Encrypted Roster Transfer (.yesusers)")
guide.paragraph("Running 3 or 10 refurbishing benches? Avoid recreating technician accounts manually on every Host Mac:")
guide.bulletList([
    ("Export on Bench A:", "Open User Management -> Bench Sync -> Export Encrypted Roster (.yesusers)... and enter a transfer passphrase. The entire user roster is encrypted with PBKDF2-HMAC-SHA512 + AES-256-GCM."),
    ("Import on Bench B:", "Copy the .yesusers file via AirDrop or your imaging SSD and choose Import Roster (.yesusers)... in Merge (add new accounts) or Replace mode. Bench B decrypts the roster and automatically re-seals every account under its own local Keychain HMAC key so technicians can sign in immediately with their existing passwords.")
], bulletColor: blueAccent)
guide.endPage()

// ===================== PAGE 4: INTEL TDM RESTORE & USB-2.0 TELEMETRY =====================
guide.beginPage(sectionTag: "Section 3 — Intel Target Disk Mode (TDM) & Live Telemetry")
guide.sectionHeading("3.", "Parallel Intel TDM Restore, Zero-⊘ Guard & Cable Telemetry", subtitle: "Restore 1–4 Intel Macs (2013–2020) simultaneously with hardware auto-ID and live speed monitoring.")

guide.subHeading("3.1 Connecting Intel Macs in Target Disk Mode")
guide.bulletList([
    ("Boot Target Mac:", "Power on the target Intel Mac while holding the T key until the Thunderbolt / USB-C icon appears on screen, then connect via Thunderbolt 3/4 or high-speed USB-C data cable."),
    ("Automatic Hardware Identification (Zero-⊘ Guard):", "Yes Restore & Backup walks native IOKit ancestors (<5 ms per disk), checks Preboot/Recovery/EFI capsules, decodes 12-char Intel serial EEEE codes, and consults the persistent Hardware Memory Cache. It automatically selects the highest officially supported macOS image and blocks incompatible OS builds to prevent the Prohibitory Sign (⊘)."),
    ("Locked FileVault / Blank SSDs:", "FileVault-locked disks are flagged in red with 1-click Complete Security Erase support. For blank T2 Macs, use the Probe Blank T2 via USB button or scan the chassis barcode (⌘B)."),
    ("APFS EFI Jumpstart (2013–2017 Non-T2 Macs):", "Built-in native yes-apfs-efi-embed automatically repairs missing APFS EFI boot loaders on older Intel Macs — eliminating '?' flashing folder errors.")
], bulletColor: blueAccent)

guide.subHeading("3.2 Live Transfer Speed (MB/s) & Slow USB-2.0 Cable Warning")
guide.calloutBox(
    title: "Instant Slow USB-2.0 Cable Detection (480 Mb/s Warning)",
    body: "Using native IOKit USB & Thunderbolt link inspection, Target Disk Restore displays each drive's negotiated link speed (e.g., THUNDERBOLT 40 Gb/s or USB 3.2 10 Gb/s). If a charge-only or USB-2.0 cable (480 Mb/s) is plugged in, an amber SLOW CABLE warning immediately alerts the technician to swap cables before starting a 30-minute slow restore!",
    accent: amberAccent
)
guide.paragraph("While any TDM restore or ASR backup runs, the live progress hero card and the top Active Operations Strip display real-time transfer speed (e.g., 420 MB/s or 1.25 GB/s) alongside elapsed time and dynamic ETA.")

guide.subHeading("3.3 Multi-Mac Ready-to-Unplug Banner & Audio/Voice Alerts")
guide.bulletList([
    ("Simultaneous Cross-Mode Bench:", "Run Intel TDM restores, Intel T2 DFU restores, Apple Silicon DFU restores, and ASR backups all at the same time — monitored uniformly in the top Active Operations Strip."),
    ("Ready-to-Unplug Banner:", "The moment any Mac completes, a green Ready-to-Unplug chip appears in the top bar with the device name and mode. Click Unplugged as you disconnect each machine."),
    ("Chime & Spoken Voice Alerts:", "Configure Audio Chime and Spoken Voice Alerts ('MacBook Pro 16 complete, ready to unplug') in Settings & CLI Reference or toggle Voice directly from the top completion bar.")
], bulletColor: greenAccent)
guide.endPage()

// ===================== PAGE 5: INTEL T2 DFU & APPLE SILICON M-SERIES DFU =====================
guide.beginPage(sectionTag: "Section 4 — Intel T2 & Apple Silicon (M1–M4) DFU Engines")
guide.sectionHeading("4.", "Intel T2 BridgeOS DFU & Apple Silicon (M1–M4) DFU Restore", subtitle: "Strictly isolated DFU engines with 1-click USB-PD VDM entry and live AMRestore telemetry.")

guide.subHeading("4.1 Intel T2 Security Chip DFU (16 Supported Models, 2018–2020)")
guide.bulletList([
    ("Built-In BridgeOS Auto-Firmware Engine:", "Automatically checks Apple's official BridgeOS feed, downloads signed BridgeOS IPSW packages into <Drive>/ipsw/, and supports offline reuse across unlimited benches."),
    ("Native USB CPID:0x8012 / BDID Hardware Probe:", "Identifies exact Intel T2 Mac models (e.g., A2141, A2179, A2251, A2289) even on completely bricked or blank-SSD machines."),
    ("Interactive 3-Second T2 DFU Countdown & 1-Click VDM:", "Guides technicians through the exact T2 keyboard sequence or triggers DFU/Restart directly over USB-PD using the bundled Universal yes-vdm-helper binary."),
    ("Seamless T2 DFU -> TDM Handoff:", "After BridgeOS Restore finishes, the verified T2 model is automatically passed to Target Disk Restore so macOS imaging starts in one click.")
], bulletColor: amberAccent)

guide.subHeading("4.2 Apple Silicon (M1, M2, M3, M4 — 47+ Models)")
guide.bulletList([
    ("DFU Restore & Revive (cfgutil / Apple Configurator):", "Wipes and flashes signed macOS IPSW firmware onto 1–4 M-Series Macs in parallel with live AMRestore step parsing — eliminating 49% apparent freezes via unified log and ANRI bulk transfer telemetry."),
    ("Built-In 1-Click USB-PD VDM DFU Entry:", "Put supported M-Series Macs into DFU mode or force-restart them directly from the Host Mac without pressing keyboard combos."),
    ("Without-DFU Host OS Content Cache:", "Enable and monitor macOS Content Caching on your Host Mac so Recovery-mode M-Series Macs download macOS at full LAN/USB speed instead of saturating shop internet."),
    ("Clean User Data & Remote OOBE ('Hello' Screen):", "Safely clear user accounts while protecting sole Volume Owners and reset M-Series Macs to the factory 'Hello' screen over direct USB/Thunderbolt SSH.")
], bulletColor: greenAccent)

guide.calloutBox(
    title: "Technical Note on USB Speed During DFU Mode",
    body: "Apple Silicon and Intel T2 Macs legitimately enumerate over USB 2.0 (480 Mb/s) during Stage 1 DFU Boot ROM before transitioning to high-speed Recovery/ANRI bulk transfer. For this reason, Slow USB-2.0 Cable warnings are intentionally scoped to Target Disk Mode storage volumes to guarantee zero false positives on DFU benches.",
    accent: tealAccent
)
guide.endPage()

// ===================== PAGE 6: BARCODE SCANNING, AUDIT ANALYTICS & QR STICKERS =====================
guide.beginPage(sectionTag: "Section 5 — Barcode Fast-Entry, Analytics & Thermal QR Stickers")
guide.sectionHeading("5.", "Barcode Scanning (⌘B), Audit Analytics & QC Label Printing", subtitle: "End-to-end shop-floor traceability from intake scan to printed 2.25\"×1.25\" thermal QC sticker.")

guide.subHeading("5.1 Fast Barcode Serial Entry (⌘B)")
guide.paragraph("Press ⌘B from anywhere in the app (or click the barcode icon in Target Disk Restore or Audit History) to open the Fast Barcode Serial Entry sheet. Compatible with any USB HID or Bluetooth 1D/2D barcode scanner:")
guide.bulletList([
    ("Automatic Apple Box Prefix Stripping:", "Scanning an Apple retail box barcode like SC02ZK123MD6R automatically strips the leading 'S', uppercases and cleans whitespace, yielding C02ZK123MD6R."),
    ("Live Context Routing:", "In Target Disk Restore, scanning populates the target's QC serial and instantly decodes Intel 12-char EEEE model codes. In Audit History, scanning jumps straight to that unit's complete restore record.")
], bulletColor: blueAccent)

guide.subHeading("5.2 Technician Throughput Analytics & QC Certificates")
guide.bulletList([
    ("Per-Technician KPI Strip:", "Audit History displays clickable per-technician badges (e.g., @alex_tech • 14 today / 128 total • 98% pass) alongside a Technician dropdown filter."),
    ("Full PDF Quality Control Certificates:", "Export single-page Letter PDF QC Certificates including hardware specs, SMART status, restored macOS image, Technician (Operator) attribution, and a pre-filled Verified By: @<operator> sign-off line.")
], bulletColor: tealAccent)

guide.subHeading("5.3 Thermal 2.25\" × 1.25\" QC Sticker & QR Code Printing")
guide.paragraph("Click the QR Label button on any Audit History row to print directly to a Dymo / Zebra / Rollo 2.25\" × 1.25\" (57mm × 32mm) thermal label printer, or export the exact 162 × 90 pt vector PDF sticker.")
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
guide.endPage()

// ===================== PAGE 7: BACKUP, MASTER DRIVE BUILDER & RECOVERY CLI =====================
guide.beginPage(sectionTag: "Section 6 — Master Images, Multi-Boot Drives & Recovery CLI")
guide.sectionHeading("6.", "Backup Hub, Master Drive Builder & Offline Recovery CLI", subtitle: "Capture clean golden images, build multi-OS installer drives, and restore offline in macOS Recovery.")

guide.subHeading("6.1 Backup, Master Images & Official Installers Hub (Admin)")
guide.bulletList([
    ("ASR Golden Image Capture:", "Capture any external macOS volume into a compressed ULFO or UDZO master .dmg with automatic Clean OOBE ('Hello' Screen) preparation and ASR scan-for-restore verification."),
    ("Resumable Master Feed & Apple Installers:", "Download official Apple macOS installers directly via softwareupdate, or pull golden .dmg libraries from your shop's HTTPS master feed with SHA-256 verification."),
    ("Automated Master Multi-Boot Bench Drive Builder:", "Partition and flash a single external SSD with multiple bootable macOS installers plus your portable Yes Restore & Backup.app and image library in one unattended pass.")
], bulletColor: blueAccent)

guide.subHeading("6.2 Standalone Offline macOS Recovery Environment CLI")
guide.paragraph("Click Deploy to External SSD in Dashboard or Settings to copy Yes Restore & Backup.app and the /Volumes/<Drive>/macdeploy launcher onto your bench SSD. Boot any Intel Mac into macOS Recovery (⌘R), open Utilities -> Terminal, and run:")
guide.codeBlock([
    "# Interactive Recovery Menu (works offline in Bash 3.2 Recovery shells)",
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
    "# Safe 'Hello' Screen Sysprep on a freshly configured master Mac",
    "sudo /Volumes/os/macdeploy sysprep --shutdown"
])
guide.endPage()

// ===================== PAGE 8: SAFETY GUARDRAILS, SHORTCUTS & TROUBLESHOOTING =====================
guide.beginPage(sectionTag: "Section 7 — Safety Guardrails, Shortcuts & Troubleshooting")
guide.sectionHeading("7.", "Safety Guardrails, Keyboard Shortcuts & Quick Reference", subtitle: "Multi-layer protection for your Host MacBook and fast answers for bench issues.")

guide.subHeading("7.1 Built-In Multi-Layer Safety Protections")
guide.bulletList([
    ("Host MacBook Hard Isolation:", "Your Host Mac's internal/boot SSD, serial number, Board-ID, and local IP addresses (127.0.0.1, ::1, LAN IPs) are permanently hidden and hard-blocked from every Restore, Erase, Backup, and Remote OOBE action."),
    ("Imaging Drive Write-Protection:", "The active external imaging drive holding your imgs/ library is automatically locked against accidental erase or TDM targeting."),
    ("Dry-Run Safe Simulation Mode:", "Admins can toggle Dry-Run Mode in Settings to preview every destructive engine command end-to-end without modifying any physical disk."),
    ("Automatic Sleep & App Nap Prevention:", "IOPMAssertion sleep protection keeps the Host Mac awake automatically whenever any TDM, DFU, Backup, Download, or Sync job is active.")
], bulletColor: greenAccent)

guide.subHeading("7.2 Bench Keyboard Shortcuts")
guide.table(
    headers: ["Shortcut", "Action"],
    rows: [
        ["⌘B", "Open Fast Barcode Serial Entry sheet (auto-strips Apple 'S' prefix)"],
        ["⌘R", "Refresh connected disks, DFU devices, images, and preflight checks"],
        ["⌘,", "Open Settings & CLI Reference (Admin)"],
        ["⌘+ / ⌘-", "Zoom Live Console output font size inside active job viewers"]
    ],
    colRatios: [0.22, 0.78]
)

guide.subHeading("7.3 Quick Troubleshooting Reference")
guide.table(
    headers: ["Symptom", "Recommended Fix"],
    rows: [
        ["FDA prompts reappear after app update", "Open Permissions -> Permanent Full Disk Access -> click Auto-Fix & Lock Across Updates once, grant FDA once, and relaunch."],
        ["Slow TDM restore (~35 MB/s)", "Check for the amber SLOW CABLE (USB 2.0 480 Mb/s) badge in Target Disk Restore and swap to a Thunderbolt 3/4 or USB-3.2 10 Gb/s cable."],
        ["2013–2017 Intel Mac shows '?' folder", "Connect in TDM and click Repair Intel Boot (apfs.efi) in Target Disk Restore (takes ~5 seconds)."],
        ["M-Series / T2 DFU stalls around 49%", "Normal during ANRI bulk transfer — monitor live AMRestore telemetry steps in the Hero Card before unplugging."],
        ["Blank Intel T2 Mac model unknown", "Click Probe Blank T2 via USB, scan the bottom-case barcode (⌘B), or type the A-Number (e.g., A2141, A2179)."]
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
