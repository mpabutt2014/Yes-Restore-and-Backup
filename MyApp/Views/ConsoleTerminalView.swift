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
        ConsoleLineSeverity.classify(text)
    }

    static func lineStyle(for severity: ConsoleLineSeverity, darkTheme: Bool, accentColor: Color = .blue) -> (color: Color, weight: Font.Weight) {
        let color = lineColor(for: severity, darkTheme: darkTheme, accentColor: accentColor)
        let weight = lineWeight(for: severity)
        return (color, weight)
    }

    static func lineStyle(for text: String, darkTheme: Bool, accentColor: Color = .blue) -> (color: Color, weight: Font.Weight) {
        lineStyle(for: ConsoleLineSeverity.classify(text), darkTheme: darkTheme, accentColor: accentColor)
    }

    static func matches(line: ConsoleLine, filter: ConsoleLogFilter, searchText: String) -> Bool {
        let sev = line.severity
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
            return line.text.localizedCaseInsensitiveContains(trimmedQuery)
        }
        return true
    }

    static func matches(line text: String, filter: ConsoleLogFilter, searchText: String) -> Bool {
        let sev = ConsoleLineSeverity.classify(text)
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
        let trimmedQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard filter != .all || !trimmedQuery.isEmpty else {
            return lines
        }
        return lines.filter { line in
            switch filter {
            case .all:
                break
            case .milestones:
                if line.severity == .info {
                    return false
                }
            case .warningsAndErrors:
                if line.severity != .error && line.severity != .warning {
                    return false
                }
            }
            if !trimmedQuery.isEmpty {
                return line.text.localizedCaseInsensitiveContains(trimmedQuery)
            }
            return true
        }
    }

    static func lineColor(for severity: ConsoleLineSeverity, darkTheme: Bool, accentColor: Color = .blue) -> Color {
        if darkTheme {
            switch severity {
            case .error: return Color(red: 1.0, green: 0.42, blue: 0.42)
            case .warning: return Color(red: 1.0, green: 0.74, blue: 0.30)
            case .success: return Color(red: 0.35, green: 0.90, blue: 0.52)
            case .milestone: return Color(red: 0.42, green: 0.76, blue: 1.0)
            case .info: return TerminalTheme.darkForeground
            }
        } else {
            switch severity {
            case .error: return .red
            case .warning: return .orange
            case .success: return .green
            case .milestone: return accentColor
            case .info: return .primary
            }
        }
    }

    static func lineColor(for text: String, darkTheme: Bool, accentColor: Color = .blue) -> Color {
        lineColor(for: ConsoleLineSeverity.classify(text), darkTheme: darkTheme, accentColor: accentColor)
    }

    static func lineWeight(for severity: ConsoleLineSeverity) -> Font.Weight {
        switch severity {
        case .error, .milestone, .success:
            return .semibold
        case .warning:
            return .medium
        case .info:
            return .regular
        }
    }

    static func lineWeight(for text: String) -> Font.Weight {
        lineWeight(for: ConsoleLineSeverity.classify(text))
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
    let showProgressHero: Bool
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
    @State private var showingDisplayPopover: Bool = false
    @State private var copiedConfirmation: Bool = false
    @State private var exportedConfirmation: Bool = false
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
        showProgressHero: Bool = true,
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
        self.showProgressHero = showProgressHero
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

    private var isFilterActive: Bool {
        logFilter != .all || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var displayedLines: [ConsoleLine] {
        ConsoleFormatting.filteredLines(activeSourceLines, filter: logFilter, searchText: searchText)
    }

    private var errorAndWarnCount: Int {
        activeSourceLines.reduce(0) { count, line in
            count + ((line.severity == .error || line.severity == .warning) ? 1 : 0)
        }
    }

    private var shouldRenderProgressHero: Bool {
        showProgressHero && (isRunning || resultMessage != nil || progress > 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            headerBar

            if shouldRenderProgressHero {
                activeStepHeroBanner
            }

            controlsToolbar(isPoppedOut: false)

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
                StatusPill(text: "DRY-RUN", tint: .orange)
            }

            if showAwakeBadge {
                StatusPill(text: "Awake", icon: "bolt.shield.fill", tint: .green)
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
                        Label("Logs (\(savedLogsCount))", systemImage: "clock.arrow.circlepath")
                    } else {
                        Label("Saved Logs", systemImage: "clock.arrow.circlepath")
                    }
                }
                .controlSize(.small)
                .help("Browse archived job logs")
            }

            Button {
                copyConsoleToPasteboard(filteredOnly: isFilterActive)
            } label: {
                Label(
                    copiedConfirmation ? "Copied!" : (isFilterActive ? "Copy Filtered" : "Copy"),
                    systemImage: copiedConfirmation ? "checkmark" : "doc.on.doc"
                )
            }
            .controlSize(.small)
            .disabled(activeSourceLines.isEmpty)

            Button {
                exportConsoleToFile()
            } label: {
                Label(exportedConfirmation ? "Saved!" : "Export", systemImage: exportedConfirmation ? "checkmark" : "square.and.arrow.up")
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
        let heroTint: Color = didFail ? .red : (isRunning ? accentColor : .green)
        let statusHeadline = isRunning
            ? (currentStep.isEmpty ? "Working…" : currentStep)
            : (resultMessage ?? (currentStep.isEmpty ? "Completed" : currentStep))
        let pctInt = Int((max(0, min(1.0, progress)) * 100.0).rounded())

        return VStack(alignment: .leading, spacing: 8) {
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

                ConsoleElapsedETALeaf(
                    startedAt: startedAt,
                    completedAt: completedAt,
                    progress: progress,
                    isRunning: isRunning,
                    accentColor: accentColor
                )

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
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                .stroke(heroTint.opacity(0.25), lineWidth: 1)
        )
    }

    // MARK: - Compact, Non-Overflowing Console Toolbar

    private func controlsToolbar(isPoppedOut: Bool) -> some View {
        HStack(spacing: 8) {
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
            .frame(maxWidth: 265)

            HStack(spacing: 4) {
                TextField("Filter log…", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .frame(minWidth: 110, maxWidth: 175)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Clear search filter")
                    .accessibilityLabel("Clear search filter")
                }
            }

            if isFilterActive && !activeSourceLines.isEmpty {
                Text("\(displayedLines.count)/\(activeSourceLines.count)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if let rawLines, !rawLines.isEmpty {
                Toggle("Raw", isOn: $showRawOutput)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .help("Show untouched raw cfgutil output instead of formatted milestones.")
            }

            Spacer(minLength: 4)

            Button {
                autoScrollEnabled.toggle()
                if autoScrollEnabled {
                    scrollToBottomTrigger += 1
                }
            } label: {
                Label(
                    autoScrollEnabled ? "Follow" : "Paused",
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
                .accessibilityLabel("Jump to latest console line")
            }

            Button {
                showingDisplayPopover.toggle()
            } label: {
                Image(systemName: "textformat.size")
            }
            .controlSize(.small)
            .help("Console display options (font size, theme\(isPoppedOut ? "" : ", height"))")
            .accessibilityLabel("Console display options")
            .popover(isPresented: $showingDisplayPopover, arrowEdge: .bottom) {
                displayOptionsPopover(isPoppedOut: isPoppedOut)
            }

            if !isPoppedOut {
                Button {
                    showingPopOutSheet = true
                } label: {
                    Label("Expand", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                .controlSize(.small)
                .help("Open full-height live console view")
            }
        }
    }

    private func displayOptionsPopover(isPoppedOut: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Console Display")
                .font(.caption.bold())
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Text("Font Size")
                    .font(.caption)
                Spacer()
                Button("A−") {
                    storedFontSize = ConsoleFormatting.clampedFontSize(fontSize - ConsoleFormatting.fontStep)
                }
                .controlSize(.small)
                .disabled(fontSize <= ConsoleFormatting.minFontSize)
                .accessibilityLabel("Decrease console font size")

                Text("\(Int(fontSize)) pt")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .frame(minWidth: 34)

                Button("A+") {
                    storedFontSize = ConsoleFormatting.clampedFontSize(fontSize + ConsoleFormatting.fontStep)
                }
                .controlSize(.small)
                .disabled(fontSize >= ConsoleFormatting.maxFontSize)
                .accessibilityLabel("Increase console font size")
            }

            Toggle("Dark High-Contrast Theme", isOn: $useDarkTerminal)
                .font(.caption)
                .controlSize(.small)

            if !isPoppedOut {
                Picker("Height", selection: $heightMode) {
                    ForEach(ConsoleHeightMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
            }
        }
        .padding(12)
        .frame(width: 230)
    }

    // MARK: - Terminal Output ScrollView

    private func terminalScrollBox(minHeight: CGFloat, maxHeight: CGFloat) -> some View {
        let terminalBg: Color = useDarkTerminal
            ? TerminalTheme.darkBackground
            : TerminalTheme.lightBackground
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
                            let style = ConsoleFormatting.lineStyle(
                                for: line.severity,
                                darkTheme: useDarkTerminal,
                                accentColor: accentColor
                            )
                            Text(line.text)
                                .font(.system(size: fontSize, weight: style.weight, design: .monospaced))
                                .foregroundStyle(style.color)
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
            .clipShape(RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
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
                if isRunning, let onCancel {
                    Button(isCancelling ? "Cancelling…" : "Cancel", role: .destructive) {
                        onCancel()
                    }
                    .disabled(isCancelling)
                }
                Button {
                    copyConsoleToPasteboard(filteredOnly: false)
                } label: {
                    Label(copiedConfirmation ? "Copied!" : "Copy All", systemImage: copiedConfirmation ? "checkmark" : "doc.on.doc")
                }
                Button {
                    exportConsoleToFile()
                } label: {
                    Label(exportedConfirmation ? "Saved!" : "Export .log", systemImage: exportedConfirmation ? "checkmark" : "square.and.arrow.up")
                }
                Button("Close") {
                    showingPopOutSheet = false
                }
                .keyboardShortcut(.cancelAction)
            }

            if isRunning || resultMessage != nil || progress > 0 {
                activeStepHeroBanner
            }

            controlsToolbar(isPoppedOut: true)

            terminalScrollBox(minHeight: 460, maxHeight: .infinity)
        }
        .padding(18)
        .frame(minWidth: 900, minHeight: 640)
    }

    // MARK: - Actions

    private func copyConsoleToPasteboard(filteredOnly: Bool) {
        let source = filteredOnly ? displayedLines : activeSourceLines
        let fullText = source.map(\.text).joined(separator: "\n")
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
            if (try? fullText.write(to: dest, atomically: true, encoding: .utf8)) != nil {
                exportedConfirmation = true
                Task {
                    try? await Task.sleep(for: .seconds(1.8))
                    exportedConfirmation = false
                }
            }
        }
    }
}

/// Scoped 1-second timer leaf so only the elapsed/ETA labels re-render while a console job is active.
private struct ConsoleElapsedETALeaf: View {
    let startedAt: Date?
    let completedAt: Date?
    let progress: Double
    let isRunning: Bool
    let accentColor: Color

    var body: some View {
        if isRunning {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                content(now: context.date)
            }
        } else {
            content(now: completedAt ?? Date())
        }
    }

    @ViewBuilder
    private func content(now: Date) -> some View {
        if let elapsed = OperationStageMapper.formatElapsed(
            startedAt: startedAt,
            completedAt: isRunning ? nil : completedAt,
            now: now
        ) {
            Label(elapsed, systemImage: "timer")
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
        }

        if let eta = OperationStageMapper.formatETA(
            startedAt: startedAt,
            progress: progress,
            isRunning: isRunning,
            now: now
        ) {
            Text("• \(eta)")
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(accentColor)
        }
    }
}
