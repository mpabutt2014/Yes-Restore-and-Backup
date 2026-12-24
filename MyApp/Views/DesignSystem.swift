//
//  DesignSystem.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import SwiftUI

nonisolated enum AppRadius {
    static let sm: CGFloat = 6
    static let md: CGFloat = 8
    static let lg: CGFloat = 10
}

nonisolated enum TerminalTheme {
    static let darkBackground = Color(red: 0.067, green: 0.078, blue: 0.094)
    static let darkForeground = Color(red: 0.91, green: 0.93, blue: 0.96)
    static let lightBackground = Color(nsColor: .textBackgroundColor)
    static let lightForeground = Color(nsColor: .labelColor)
}

nonisolated enum NoticeTone {
    case info
    case success
    case warning
    case error

    var tint: Color {
        switch self {
        case .info: return .blue
        case .success: return .green
        case .warning: return .orange
        case .error: return .red
        }
    }
}

/// Maps semantic green/orange/teal tints to WCAG AA accessible fills and foregrounds in Light Mode
/// (≥ 4.5:1 contrast with white button labels or light window surfaces) while keeping vibrant colors in Dark Mode.
nonisolated enum BenchAccessibleColor {
    static func fill(for tint: Color, colorScheme: ColorScheme) -> Color {
        guard colorScheme == .light else { return tint }
        if tint == .green {
            return Color(red: 0.08, green: 0.49, blue: 0.22)
        }
        if tint == .orange {
            return Color(red: 0.72, green: 0.34, blue: 0.0)
        }
        if tint == .teal {
            return Color(red: 0.04, green: 0.46, blue: 0.54)
        }
        return tint
    }

    static func foreground(for tint: Color, colorScheme: ColorScheme) -> Color {
        guard colorScheme == .light else { return tint }
        if tint == .green {
            return Color(red: 0.06, green: 0.44, blue: 0.19)
        }
        if tint == .orange {
            return Color(red: 0.68, green: 0.31, blue: 0.0)
        }
        if tint == .teal {
            return Color(red: 0.03, green: 0.42, blue: 0.50)
        }
        return tint
    }
}

/// Wrapping horizontal flow layout so action button bars, filter strips, and badge clusters
/// wrap cleanly at narrow window widths (980–1100 px) without clipping.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8
    var alignment: VerticalAlignment = .center

    private struct Row {
        var indices: [Int] = []
        var sizes: [CGSize] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = computeRows(maxWidth: proposal.width ?? .infinity, subviews: subviews)
        guard !rows.isEmpty else { return .zero }
        let totalHeight = rows.reduce(CGFloat(0)) { $0 + $1.height }
            + CGFloat(max(0, rows.count - 1)) * lineSpacing
        let maxRowWidth = rows.map(\.width).max() ?? 0
        let width: CGFloat
        if let proposedWidth = proposal.width, proposedWidth.isFinite {
            width = max(maxRowWidth, min(proposedWidth, maxRowWidth))
        } else {
            width = maxRowWidth
        }
        return CGSize(width: width, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = computeRows(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        for row in rows {
            var x = bounds.minX
            for (index, size) in zip(row.indices, row.sizes) {
                let yOffset: CGFloat
                switch alignment {
                case .top:
                    yOffset = 0
                case .bottom:
                    yOffset = row.height - size.height
                default:
                    yOffset = (row.height - size.height) / 2
                }
                subviews[index].place(
                    at: CGPoint(x: x, y: y + yOffset),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: size.width, height: size.height)
                )
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private func computeRows(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        let limit = maxWidth.isFinite && maxWidth > 0 ? maxWidth : CGFloat.greatestFiniteMagnitude
        var rows: [Row] = []
        var current = Row()

        for index in subviews.indices {
            let measured = subviews[index].sizeThatFits(
                ProposedViewSize(width: limit < .greatestFiniteMagnitude ? limit : nil, height: nil)
            )
            let itemWidth = min(measured.width, limit)
            let itemSize = CGSize(width: itemWidth, height: measured.height)

            if !current.indices.isEmpty && (current.width + spacing + itemSize.width) > limit {
                rows.append(current)
                current = Row()
            }

            if !current.indices.isEmpty {
                current.width += spacing
            }
            current.indices.append(index)
            current.sizes.append(itemSize)
            current.width += itemSize.width
            current.height = max(current.height, itemSize.height)
        }

        if !current.indices.isEmpty {
            rows.append(current)
        }
        return rows
    }
}

/// High-visibility workshop completion handoff card ("SAFE TO UNPLUG") shared across
/// Intel TDM, Intel T2 DFU, Apple Silicon DFU, and LiveOperationProgressHero.
struct SafeToUnplugBannerCard: View {
    let deviceLabel: String
    var detail: String? = nil
    var statusBadge: String = "Auto-Ejected"
    var hardwareQC: HardwareQCSnapshot? = nil
    var compact: Bool = false
    var onPrintQRSticker: (() -> Void)? = nil
    var onDismiss: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let greenFill = BenchAccessibleColor.fill(for: .green, colorScheme: colorScheme)
        let greenText = BenchAccessibleColor.foreground(for: .green, colorScheme: colorScheme)

        VStack(alignment: .leading, spacing: compact ? 6 : 8) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "checkmark.seal.fill")
                    .font(compact ? .title3 : .title2)
                    .foregroundStyle(.white)
                    .frame(width: compact ? 30 : 38, height: compact ? 30 : 38)
                    .background(greenFill)
                    .clipShape(RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    FlowLayout(spacing: 6, lineSpacing: 4) {
                        Text("SAFE TO UNPLUG")
                            .font(compact ? .caption.weight(.heavy) : .subheadline.weight(.heavy))
                            .foregroundStyle(greenText)

                        if !statusBadge.isEmpty {
                            StatusPill(text: statusBadge, icon: "cable.connector.slash", tint: .green)
                        }
                    }

                    Text(deviceLabel)
                        .font(compact ? .caption.bold() : .callout.bold())
                        .foregroundStyle(.primary)
                        .lineLimit(2)

                    if let detail, !detail.isEmpty {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }

                Spacer(minLength: 6)

                FlowLayout(spacing: 6, lineSpacing: 6) {
                    if let onPrintQRSticker {
                        Button(action: onPrintQRSticker) {
                            Label("Print QC QR Sticker", systemImage: "qrcode")
                        }
                        .buttonStyle(BenchSecondaryButtonStyle(tint: .green, compact: true))
                        .help("Print 2.25\" × 1.25\" thermal QC QR sticker")
                    }

                    if let onDismiss {
                        Button(action: onDismiss) {
                            Label("Unplugged ✓", systemImage: "checkmark")
                        }
                        .buttonStyle(BenchPrimaryButtonStyle(tint: .green, compact: true))
                        .help("Confirm cable unplugged and dismiss handoff banner")
                    }
                }
            }

            if let qc = hardwareQC, !qc.compactSummary.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "cpu")
                        .font(.caption2)
                        .foregroundStyle(greenText)
                    Text("Hardware QC: \(qc.compactSummary)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(greenFill.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
            }
        }
        .padding(compact ? 9 : 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                .fill(greenFill.opacity(colorScheme == .light ? 0.10 : 0.14))
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                .stroke(greenFill.opacity(colorScheme == .light ? 0.55 : 0.45), lineWidth: 1.5)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Safe to unplug \(deviceLabel), \(statusBadge)")
    }
}

/// Consistent capsule status pill shared across bench headers, cards, and progress heroes.
struct StatusPill: View {
    let text: String
    var icon: String? = nil
    var tint: Color = .secondary

    @Environment(\.colorScheme) private var colorScheme

    init(text: String, icon: String? = nil, tint: Color = .secondary) {
        self.text = text
        self.icon = icon
        self.tint = tint
    }

    init(text: String, color: Color, icon: String? = nil) {
        self.text = text
        self.icon = icon
        self.tint = color
    }

    var body: some View {
        let fgTint = BenchAccessibleColor.foreground(for: tint, colorScheme: colorScheme)
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon)
                    .font(.caption2.weight(.semibold))
            }
            Text(text)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(fgTint.opacity(colorScheme == .light ? 0.13 : 0.14))
        .foregroundStyle(fgTint)
        .clipShape(Capsule())
    }
}

/// Compact inline callout strip used for actionable warnings, quick tips, and inline errors.
struct InlineNoticeBar<Trailing: View>: View {
    let icon: String
    let message: String
    var tint: Color = .blue
    @ViewBuilder var trailing: () -> Trailing

    @Environment(\.colorScheme) private var colorScheme

    init(
        icon: String,
        message: String,
        tint: Color = .blue,
        @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }
    ) {
        self.icon = icon
        self.message = message
        self.tint = tint
        self.trailing = trailing
    }

    init(
        icon: String,
        message: String,
        tone: NoticeTone,
        @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }
    ) {
        self.icon = icon
        self.message = message
        self.tint = tone.tint
        self.trailing = trailing
    }

    var body: some View {
        let fgTint = BenchAccessibleColor.foreground(for: tint, colorScheme: colorScheme)
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.callout)
                .foregroundStyle(fgTint)
            Text(message)
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            trailing()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                .fill(fgTint.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                .stroke(fgTint.opacity(0.28), lineWidth: 1)
        )
    }
}

extension InlineNoticeBar where Trailing == AnyView {
    init(
        icon: String,
        message: String,
        tone: NoticeTone,
        onDismiss: @escaping () -> Void
    ) {
        self.icon = icon
        self.message = message
        self.tint = tone.tint
        self.trailing = {
            AnyView(
                Button("Dismiss", action: onDismiss)
                    .buttonStyle(.borderless)
                    .font(.caption)
            )
        }
    }
}

/// Pinned bottom material bar so primary restore/deploy CTAs stay one click away without scrolling.
struct StickyBottomActionBar<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                content()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(.regularMaterial)
        }
    }
}

/// Native-feeling full-width menu row for MenuBarExtra window popovers.
struct MenuBarActionRow: View {
    let title: String
    let systemImage: String
    var tint: Color? = nil
    var badge: String? = nil
    var disabled: Bool = false
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    var body: some View {
        let resolvedTint = tint.map { BenchAccessibleColor.foreground(for: $0, colorScheme: colorScheme) }
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.callout)
                    .frame(width: 16)
                    .foregroundStyle(disabled ? Color.secondary.opacity(0.55) : (resolvedTint ?? .primary))
                Text(title)
                    .font(.callout)
                    .foregroundStyle(disabled ? Color.secondary.opacity(0.55) : (resolvedTint ?? .primary))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let badge {
                    Text(badge)
                        .font(.caption2.bold())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background((resolvedTint ?? .accentColor).opacity(0.16))
                        .foregroundStyle(resolvedTint ?? .accentColor)
                        .clipShape(Capsule())
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous)
                    .fill(isHovering && !disabled ? Color.accentColor.opacity(0.14) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { isHovering = $0 }
    }
}
// MARK: - High-Visibility Bench Button System (Standard User & Workshop Contrast)

/// High-contrast solid filled primary button designed for bright workshop lighting,
/// quick glancing, and instant semantic color recognition in both Light and Dark Mode.
struct BenchPrimaryButtonStyle: ButtonStyle {
    var tint: Color = .accentColor
    var fullWidth: Bool = false
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        BenchPrimaryButtonBody(
            configuration: configuration,
            tint: tint,
            fullWidth: fullWidth,
            compact: compact
        )
    }
}

private struct BenchPrimaryButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let tint: Color
    let fullWidth: Bool
    let compact: Bool

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    var body: some View {
        let accessibleFill = BenchAccessibleColor.fill(for: tint, colorScheme: colorScheme)
        configuration.label
            .font(compact ? .caption.weight(.semibold) : .callout.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, compact ? 11 : 14)
            .padding(.vertical, compact ? 6 : 8)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: compact ? 28 : 34)
            .background(
                RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                    .fill(isEnabled ? accessibleFill.opacity(configuration.isPressed ? 0.78 : (isHovering ? 0.92 : 1.0)) : Color.secondary.opacity(0.32))
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                    .stroke(Color.white.opacity(isEnabled ? 0.22 : 0.08), lineWidth: 1)
            )
            .shadow(color: isEnabled ? accessibleFill.opacity(isHovering ? 0.30 : 0.18) : .clear, radius: isHovering ? 4 : 2, y: 1)
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .contentShape(RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))
            .onHover { isHovering = $0 }
    }
}

/// High-contrast tinted secondary button with crisp border + bold icon/text so bench
/// actions stay unmistakable without relying on faint default gray macOS bezels.
struct BenchSecondaryButtonStyle: ButtonStyle {
    var tint: Color = .accentColor
    var fullWidth: Bool = false
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        BenchSecondaryButtonBody(
            configuration: configuration,
            tint: tint,
            fullWidth: fullWidth,
            compact: compact
        )
    }
}

private struct BenchSecondaryButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let tint: Color
    let fullWidth: Bool
    let compact: Bool

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    var body: some View {
        let accessibleTint = BenchAccessibleColor.foreground(for: tint, colorScheme: colorScheme)
        configuration.label
            .font(compact ? .caption.weight(.semibold) : .callout.weight(.semibold))
            .foregroundStyle(isEnabled ? accessibleTint : Color.secondary.opacity(0.65))
            .padding(.horizontal, compact ? 10 : 13)
            .padding(.vertical, compact ? 6 : 8)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: compact ? 28 : 34)
            .background(
                RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                    .fill(
                        isEnabled
                            ? accessibleTint.opacity(configuration.isPressed ? 0.24 : (isHovering ? 0.20 : 0.13))
                            : Color.secondary.opacity(0.08)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                    .stroke(
                        isEnabled
                            ? accessibleTint.opacity(isHovering ? 0.78 : 0.52)
                            : Color.secondary.opacity(0.22),
                        lineWidth: 1.25
                    )
            )
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .contentShape(RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))
            .onHover { isHovering = $0 }
    }
}

/// High-visibility clickable workbench tile used on the Standard User Dashboard.
struct BenchActionTileCard: View {
    let title: String
    let value: String
    let subtitle: String
    let ctaLabel: String
    let icon: String
    let tint: Color
    var isHighlighted: Bool = false
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    var body: some View {
        let accessibleFill = BenchAccessibleColor.fill(for: tint, colorScheme: colorScheme)
        let accessibleFg = BenchAccessibleColor.foreground(for: tint, colorScheme: colorScheme)

        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: icon)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(accessibleFill)
                        .clipShape(RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))

                    Spacer()

                    Text(value)
                        .font(.title.bold().monospacedDigit())
                        .foregroundStyle(isHighlighted ? accessibleFg : .primary)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 2)

                HStack {
                    Text(ctaLabel)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(accessibleFill.opacity(isHovering ? 0.95 : 0.88))
                        .clipShape(Capsule())
                    Spacer()
                    Image(systemName: "arrow.right.circle.fill")
                        .font(.callout)
                        .foregroundStyle(accessibleFg)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 132, alignment: .leading)
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous)
                    .fill(isHighlighted || isHovering ? accessibleFill.opacity(0.11) : Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous)
                    .stroke(
                        isHighlighted || isHovering ? accessibleFill.opacity(0.65) : accessibleFill.opacity(0.28),
                        lineWidth: isHighlighted || isHovering ? 1.5 : 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}
