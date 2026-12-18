//
//  ConsoleTerminalView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Console Preferences, Filtering & Pure Helpers

nonisolated enum ConsoleLogFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case milestones = "Milestones"
    case warningsAndErrors = "Errors & Warns"

    var id: String { rawValue }
}

nonisolated enum ConsoleHeightMode: String, CaseIterable, Sendable {
    case standard = "Standard"
    case tall = "Tall"

    var minHeight: CGFloat {
        switch self {
        case .standard: return 220
        case .tall: return 420
        }
    }

    var maxHeight: CGFloat {
        switch self {
        case .standard: return 320
        case .tall: return 540
        }
    }
}

nonisolated enum ConsoleLineSeverity: Equatable, Sendable {
    case error
    case warning
    case success
    case milestone
    case info
}

nonisolated enum ConsoleFormatting {
    static let defaultFontSize: Double = 14.0
    static let minFontSize: Double = 12.0
    static let maxFontSize: Double = 22.0
    static let fontStep: Double = 1.0

    static func clampedFontSize(_ value: Double) -> Double {
        let rounded = value.rounded()
        return max(minFontSize, min(maxFontSize, rounded))
    }

    static func severity(for text: String) -> ConsoleLineSeverity {
        let upper = text.uppercased()
        if text.contains("[ERROR]")
            || upper.contains("FAILED")
            || text.contains("AMRestoreErrorDomain")
            || text.contains("❌")
            || text.localizedCaseInsensitiveContains("error:") {
            return .error
        }
        if text.contains("[WARN]")
            || upper.contains("WARNING")
            || text.contains("⚠️") {
            return .warning
        }
        if text.contains("[DONE]")
            || text.contains("[OK]")
            || text.contains("✅")
            || text.localizedCaseInsensitiveContains("succeeded")
            || text.localizedCaseInsensitiveContains("completed successfully") {
            return .success
        }
        if text.hasPrefix("===")
            || text.contains("[STEP ")
            || text.range(of: #"\[[0-9]+/[0-9]+\]"#, options: .regularExpression) != nil
            || text.hasPrefix("[DRY-RUN]") {
            return .milestone
        }
        return .info
    }

    static func matches(line text: String, filter: ConsoleLogFilter, searchText: String) -> Bool {
        let sev = severity(for: text)
        switch filter {
        case .all:
            break
        case .milestones:
            if sev == .info {
                return false
            }
        case .warningsAndErrors:
            if sev != .error && sev != .warning {
                return false
            }
        }

        let trimmedQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedQuery.isEmpty {
            return text.localizedCaseInsensitiveContains(trimmedQuery)
        }
        return true
    }

    static func filteredLines(
        _ lines: [ConsoleLine],
        filter: ConsoleLogFilter,
        searchText: String
    ) -> [ConsoleLine] {
        guard filter != .all || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return lines
        }
        return lines.filter { matches(line: $0.text, filter: filter, searchText: searchText) }
    }
}

// MARK: - Shared Bench-Readable Live Console Surface (Intel + Apple Silicon)

struct ConsoleTerminalView: View {
    let title: String
    let subtitle: String?
    let lines: [ConsoleLine]
    let rawLines: [ConsoleLine]?
    let emptyPlaceholder: String
    let isRunning: Bool
    let isDryRun: Bool
    let didFail: Bool
    let progress: Double
    let currentStep: String
    let resultMessage: String?
    let startedAt: Date?
    let completedAt: Date?
    let accentColor: Color
    let showAwakeBadge: Bool
    let savedLogsCount: Int?
    let onOpenSavedLogs: (() -> Void)?
    let onCancel: (() -> Void)?
    let isCancelling: Bool
    let onClear: (() -> Void)?

    @AppStorage("YesRestoreBackup.ConsoleFontSize") private var storedFontSize: Double = ConsoleFormatting.defaultFontSize
    @AppStorage("YesRestoreBackup.ConsoleDarkTheme") private var useDarkTerminal: Bool = true
    @AppStorage("YesRestoreBackup.ConsoleAutoScroll") private var autoScrollEnabled: Bool = true

    @State private var heightMode: ConsoleHeightMode = .standard
    @State private var logFilter: ConsoleLogFilter = .all
    @State private var searchText: String = ""
    @State private var showRawOutput: Bool = false
    @State private var showingPopOutSheet: Bool = false
    @State private var copiedConfirmation: Bool = false
    @State private var scrollToBottomTrigger: Int = 0

    init(
        title: String,
        subtitle: String? = nil,
        lines: [ConsoleLine],
        rawLines: [ConsoleLine]? = nil,
        emptyPlaceholder: String = "Ready. Live engine output will stream here.",
        isRunning: Bool = false,
        isDryRun: Bool = false,
        didFail: Bool = false,
        progress: Double = 0,
        currentStep: String = "",
        resultMessage: String? = nil,
        startedAt: Date? = nil,
        completedAt: Date? = nil,
        accentColor: Color = .blue,
        showAwakeBadge: Bool = false,
        savedLogsCount: Int? = nil,
        onOpenSavedLogs: (() -> Void)? = nil,
        onCancel: (() -> Void)? = nil,
        isCancelling: Bool = false,
        onClear: (() -> Void)? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self.lines = lines
        self.rawLines = rawLines
        self.emptyPlaceholder = emptyPlaceholder
        self.isRunning = isRunning
        self.isDryRun = isDryRun
        self.didFail = didFail
        self.progress = progress
        self.currentStep = currentStep
        self.resultMessage = resultMessage
        self.startedAt = startedAt
        self.completedAt = completedAt
        self.accentColor = accentColor
        self.showAwakeBadge = showAwakeBadge
        self.savedLogsCount = savedLogsCount
        self.onOpenSavedLogs = onOpenSavedLogs
        self.onCancel = onCancel
        self.isCancelling = isCancelling
        self.onClear = onClear
    }

    private var fontSize: Double {
        ConsoleFormatting.clampedFontSize(storedFontSize)
    }

    private var activeSourceLines: [ConsoleLine] {
        if showRawOutput, let rawLines, !rawLines.isEmpty {
            return rawLines
        }
        return lines
    }

    private var displayedLines: [ConsoleLine] {
        ConsoleFormatting.filteredLines(activeSourceLines, filter: logFilter, searchText: searchText)
    }

    private var errorAndWarnCount: Int {
        activeSourceLines.reduce(0) { count, line in
            let sev = ConsoleFormatting.severity(for: line.text)
            return count + ((sev == .error || sev == .warning) ? 1 : 0)
        }
    }

    private var showProgressHero: Bool {
        isRunning || resultMessage != nil || progress > 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerBar

            if showProgressHero {
                activeStepHeroBanner
            }

            controlsToolbar

            terminalScrollBox(minHeight: heightMode.minHeight, maxHeight: heightMode.maxHeight)
        }
        .sheet(isPresented: $showingPopOutSheet) {
            popOutConsoleSheet
        }
    }

    // MARK: - Header Bar

    private var headerBar: some View {
        HStack(spacing: 8) {
            Label(
                title.isEmpty ? "Live Output Console" : title,
                systemImage: isRunning ? "gearshape.2.fill" : "terminal.fill"
            )
            .font(.headline)
            .lineLimit(1)

            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if isDryRun && (isRunning || !activeSourceLines.isEmpty) {
                badgePill("DRY-RUN", color: .orange)
            }

            if showAwakeBadge {
                Label("Awake", systemImage: "bolt.shield.fill")
                    .font(.caption2.bold())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.green.opacity(0.18))
                    .foregroundStyle(.green)
                    .clipShape(Capsule())
                    .help("Host Mac sleep is automatically prevented via IOKit while jobs are running.")
            }

            Spacer()

            if isRunning, let onCancel {
                Button(isCancelling ? "Cancelling…" : "Cancel", role: .destructive) {
                    onCancel()
                }
                .controlSize(.small)
                .disabled(isCancelling)
            }

            if let onOpenSavedLogs {
                Button {
                    onOpenSavedLogs()
                } label: {
                    if let savedLogsCount {
                        Label("Saved Logs (\(savedLogsCount))", systemImage: "clock.arrow.circlepath")
                    } else {
                        Label("Saved Logs", systemImage: "clock.arrow.circlepath")
                    }
                }
                .controlSize(.small)
            }

            Button {
                copyConsoleToPasteboard()
            } label: {
                Label(copiedConfirmation ? "Copied!" : "Copy", systemImage: copiedConfirmation ? "checkmark" : "doc.on.doc")
            }
            .controlSize(.small)
            .disabled(activeSourceLines.isEmpty)

            Button {
                exportConsoleToFile()
            } label: {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            .controlSize(.small)
            .disabled(activeSourceLines.isEmpty)

            if let onClear {
                Button("Clear") {
                    onClear()
                }
                .controlSize(.small)
                .disabled(activeSourceLines.isEmpty || isRunning)
            }
        }
    }

    // MARK: - Large Bench-Readable Active-Step Hero Strip

    private var activeStepHeroBanner: some View {
        TimelineView(.periodic(from: .now, by: isRunning ? 1 : 60)) { context in
            let heroTint: Color = didFail ? .red : (isRunning ? accentColor : .green)
            let statusHeadline = isRunning
                ? (currentStep.isEmpty ? "Working…" : currentStep)
                : (resultMessage ?? (currentStep.isEmpty ? "Completed" : currentStep))
            let pctInt = Int(max(0, min(1.0, progress)) * 100)

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: didFail
                          ? "exclamationmark.octagon.fill"
                          : (isRunning ? "bolt.circle.fill" : "checkmark.seal.fill"))
                        .font(.title3)
                        .foregroundStyle(heroTint)

                    Text(statusHeadline)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(didFail ? .red : .primary)
                        .lineLimit(2)
                        .textSelection(.enabled)

                    Spacer()

                    if let elapsed = formattedElapsed(now: context.date) {
                        Label(elapsed, systemImage: "timer")
                            .font(.system(size: 13, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }

                    if let eta = formattedETA(now: context.date) {
                        Text("• \(eta)")
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .foregroundStyle(accentColor)
                    }

                    Text("\(pctInt)%")
                        .font(.system(size: 18, weight: .bold, design: .monospaced))
                        .foregroundStyle(heroTint)
                }

                ProgressView(value: max(0, min(1.0, progress)))
                    .progressViewStyle(.linear)
                    .tint(heroTint)
            }
            .padding(10)
            .background(heroTint.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .overlay(
                RoundedRectangle(cornerRadius: 9)
                    .stroke(heroTint.opacity(0.25), lineWidth: 1)
            )
        }
    }

    // MARK: - Font Zoom, Theme, Filter, Height & Pop-Out Toolbar

    private var controlsToolbar: some View {
        HStack(spacing: 8) {
            // Font size zoom controls
            HStack(spacing: 3) {
                Button {
                    storedFontSize = ConsoleFormatting.clampedFontSize(fontSize - ConsoleFormatting.fontStep)
                } label: {
                    Text("A−")
                        .font(.caption.bold())
                }
                .controlSize(.small)
                .disabled(fontSize <= ConsoleFormatting.minFontSize)
                .help("Decrease console font size")

                Text("\(Int(fontSize)) pt")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .frame(minWidth: 34)
                    .foregroundStyle(.secondary)

                Button {
                    storedFontSize = ConsoleFormatting.clampedFontSize(fontSize + ConsoleFormatting.fontStep)
                } label: {
                    Text("A+")
                        .font(.caption.bold())
                }
                .controlSize(.small)
                .disabled(fontSize >= ConsoleFormatting.maxFontSize)
                .help("Increase console font size")
            }

            Divider().frame(height: 16)

            // Filter picker
            Picker("Filter", selection: $logFilter) {
                ForEach(ConsoleLogFilter.allCases) { f in
                    if f == .warningsAndErrors && errorAndWarnCount > 0 {
                        Text("\(f.rawValue) (\(errorAndWarnCount))").tag(f)
                    } else {
                        Text(f.rawValue).tag(f)
                    }
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .frame(maxWidth: 280)

            // Inline search
            TextField("Filter text…", text: $searchText)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .frame(minWidth: 110, maxWidth: 170)

            if let rawLines, !rawLines.isEmpty {
                Toggle("Raw", isOn: $showRawOutput)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .help("Show untouched raw cfgutil output instead of clean formatted milestones.")
            }

            Spacer()

            // Auto-scroll toggle
            Button {
                autoScrollEnabled.toggle()
                if autoScrollEnabled {
                    scrollToBottomTrigger += 1
                }
            } label: {
                Label(
                    autoScrollEnabled ? "Auto-Scroll" : "Paused",
                    systemImage: autoScrollEnabled ? "arrow.down.to.line.circle.fill" : "pause.circle"
                )
            }
            .controlSize(.small)
            .tint(autoScrollEnabled ? accentColor : .orange)
            .help(autoScrollEnabled ? "Auto-scrolling to newest output. Click to pause." : "Auto-scroll paused. Click to resume.")

            if !autoScrollEnabled && !displayedLines.isEmpty {
                Button {
                    scrollToBottomTrigger += 1
                } label: {
                    Image(systemName: "arrow.down.circle.fill")
                }
                .controlSize(.small)
                .help("Jump to latest line")
            }

            // Theme toggle
            Button {
                useDarkTerminal.toggle()
            } label: {
                Image(systemName: useDarkTerminal ? "moon.fill" : "sun.max.fill")
            }
            .controlSize(.small)
            .help(useDarkTerminal ? "Dark High-Contrast Terminal (click for System theme)" : "System Terminal Theme (click for Dark High-Contrast)")

            // Height toggle
            Button {
                heightMode = (heightMode == .standard) ? .tall : .standard
            } label: {
                Image(systemName: heightMode == .standard ? "arrow.up.and.down.text.horizontal" : "rectangle.compress.vertical")
            }
            .controlSize(.small)
            .help(heightMode == .standard ? "Expand console height" : "Return to standard height")

            // Pop-out large sheet
            Button {
                showingPopOutSheet = true
            } label: {
                Label("Expand", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            .controlSize(.small)
            .help("Open full-height live console view")
        }
    }

    // MARK: - Terminal Output ScrollView

    private func terminalScrollBox(minHeight: CGFloat, maxHeight: CGFloat) -> some View {
        let terminalBg: Color = useDarkTerminal
            ? Color(red: 0.067, green: 0.078, blue: 0.094) // #111418 crisp dark terminal
            : Color(nsColor: .textBackgroundColor)
        let borderColor: Color = useDarkTerminal
            ? Color.white.opacity(0.14)
            : Color.secondary.opacity(0.28)

        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if displayedLines.isEmpty {
                        Text(activeSourceLines.isEmpty ? emptyPlaceholder : "No log lines match the current filter/search.")
                            .font(.system(size: fontSize, design: .monospaced))
                            .foregroundStyle(useDarkTerminal ? Color.white.opacity(0.55) : .secondary)
                            .padding(10)
                    } else {
                        ForEach(displayedLines) { line in
                            Text(line.text)
                                .font(.system(size: fontSize, weight: lineWeight(for: line.text), design: .monospaced))
                                .foregroundStyle(lineColor(for: line.text))
                                .lineSpacing(3)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(line.id)
                        }
                    }
                }
                .padding(12)
            }
            .frame(minHeight: minHeight, maxHeight: maxHeight)
            .background(terminalBg)
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .overlay(
                RoundedRectangle(cornerRadius: 9)
                    .stroke(borderColor, lineWidth: 1)
            )
            .onChange(of: displayedLines.last?.id) { _, lastID in
                guard autoScrollEnabled, let lastID else { return }
                proxy.scrollTo(lastID, anchor: .bottom)
            }
            .onChange(of: scrollToBottomTrigger) { _, _ in
                if let lastID = displayedLines.last?.id {
                    proxy.scrollTo(lastID, anchor: .bottom)
                }
            }
        }
    }

    // MARK: - Full-Height Pop-Out Console Sheet

    private var popOutConsoleSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Label(title.isEmpty ? "Live Output Console" : title, systemImage: "terminal.fill")
                    .font(.title3.bold())
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    copyConsoleToPasteboard()
                } label: {
                    Label(copiedConfirmation ? "Copied!" : "Copy All", systemImage: "doc.on.doc")
                }
                Button {
                    exportConsoleToFile()
                } label: {
                    Label("Export .log", systemImage: "square.and.arrow.up")
                }
                Button("Close") {
                    showingPopOutSheet = false
                }
                .keyboardShortcut(.cancelAction)
            }

            if showProgressHero {
                activeStepHeroBanner
            }

            controlsToolbar

            terminalScrollBox(minHeight: 460, maxHeight: .infinity)
        }
        .padding(18)
        .frame(minWidth: 900, minHeight: 640)
    }

    // MARK: - Color, Weight, Timing & Actions

    private func lineWeight(for text: String) -> Font.Weight {
        switch ConsoleFormatting.severity(for: text) {
        case .error, .milestone, .success:
            return .semibold
        case .warning:
            return .medium
        case .info:
            return .regular
        }
    }

    private func lineColor(for text: String) -> Color {
        let sev = ConsoleFormatting.severity(for: text)
        if useDarkTerminal {
            switch sev {
            case .error: return Color(red: 1.0, green: 0.42, blue: 0.42)       // crisp coral red
            case .warning: return Color(red: 1.0, green: 0.74, blue: 0.30)     // bright amber
            case .success: return Color(red: 0.35, green: 0.90, blue: 0.52)    // vivid green
            case .milestone: return Color(red: 0.42, green: 0.76, blue: 1.0)   // sky blue
            case .info: return Color(red: 0.91, green: 0.93, blue: 0.96)       // soft crisp white
            }
        } else {
            switch sev {
            case .error: return .red
            case .warning: return .orange
            case .success: return .green
            case .milestone: return accentColor
            case .info: return .primary
            }
        }
    }

    private func formattedElapsed(now: Date) -> String? {
        guard let startedAt else { return nil }
        let end = isRunning ? now : (completedAt ?? now)
        let seconds = max(0, Int(end.timeIntervalSince(startedAt)))
        return String(format: "%dm %02ds", seconds / 60, seconds % 60)
    }

    private func formattedETA(now: Date) -> String? {
        guard isRunning, let startedAt, progress >= 0.06, progress < 0.99 else { return nil }
        let elapsed = now.timeIntervalSince(startedAt)
        guard elapsed >= 4 else { return nil }
        let remaining = max(1, Int((elapsed / progress) - elapsed))
        if remaining >= 3600 {
            return String(format: "~%dh %dm left", remaining / 3600, (remaining % 3600) / 60)
        }
        return String(format: "~%dm %02ds left", remaining / 60, remaining % 60)
    }

    private func copyConsoleToPasteboard() {
        let fullText = activeSourceLines.map(\.text).joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(fullText, forType: .string)
        copiedConfirmation = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copiedConfirmation = false
        }
    }

    private func exportConsoleToFile() {
        let panel = NSSavePanel()
        panel.title = "Export Console Log"
        panel.allowedContentTypes = [.plainText]
        let slug = title
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .prefix(4)
            .joined(separator: "_")
        panel.nameFieldStringValue = "\(slug.isEmpty ? "YesRestoreBackup" : slug)_console.log"
        if panel.runModal() == .OK, let dest = panel.url {
            let fullText = activeSourceLines.map(\.text).joined(separator: "\n") + "\n"
            try? fullText.write(to: dest, atomically: true, encoding: .utf8)
        }
    }

    private func badgePill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.bold())
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.2))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }
}
