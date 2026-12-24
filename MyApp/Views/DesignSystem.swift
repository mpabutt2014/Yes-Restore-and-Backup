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

/// Consistent capsule status pill shared across bench headers, cards, and progress heroes.
struct StatusPill: View {
    let text: String
    var icon: String? = nil
    var tint: Color = .secondary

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
        .background(tint.opacity(0.14))
        .foregroundStyle(tint)
        .clipShape(Capsule())
    }
}

/// Compact inline callout strip used for actionable warnings, quick tips, and inline errors.
struct InlineNoticeBar<Trailing: View>: View {
    let icon: String
    let message: String
    var tint: Color = .blue
    @ViewBuilder var trailing: () -> Trailing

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
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.callout)
                .foregroundStyle(tint)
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
                .fill(tint.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                .stroke(tint.opacity(0.28), lineWidth: 1)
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

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.callout)
                    .frame(width: 16)
                    .foregroundStyle(disabled ? Color.secondary.opacity(0.55) : (tint ?? .primary))
                Text(title)
                    .font(.callout)
                    .foregroundStyle(disabled ? Color.secondary.opacity(0.55) : (tint ?? .primary))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let badge {
                    Text(badge)
                        .font(.caption2.bold())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background((tint ?? .accentColor).opacity(0.16))
                        .foregroundStyle(tint ?? .accentColor)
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
    @State private var isHovering = false

    var body: some View {
        configuration.label
            .font(compact ? .caption.weight(.semibold) : .callout.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, compact ? 11 : 14)
            .padding(.vertical, compact ? 6 : 8)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: compact ? 28 : 34)
            .background(
                RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                    .fill(isEnabled ? tint.opacity(configuration.isPressed ? 0.78 : (isHovering ? 0.92 : 1.0)) : Color.secondary.opacity(0.32))
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                    .stroke(Color.white.opacity(isEnabled ? 0.22 : 0.08), lineWidth: 1)
            )
            .shadow(color: isEnabled ? tint.opacity(isHovering ? 0.30 : 0.18) : .clear, radius: isHovering ? 4 : 2, y: 1)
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
    @State private var isHovering = false

    var body: some View {
        configuration.label
            .font(compact ? .caption.weight(.semibold) : .callout.weight(.semibold))
            .foregroundStyle(isEnabled ? tint : Color.secondary.opacity(0.65))
            .padding(.horizontal, compact ? 10 : 13)
            .padding(.vertical, compact ? 6 : 8)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: compact ? 28 : 34)
            .background(
                RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                    .fill(
                        isEnabled
                            ? tint.opacity(configuration.isPressed ? 0.26 : (isHovering ? 0.22 : 0.14))
                            : Color.secondary.opacity(0.08)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                    .stroke(
                        isEnabled
                            ? tint.opacity(isHovering ? 0.75 : 0.50)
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

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: icon)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(tint)
                        .clipShape(RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))

                    Spacer()

                    Text(value)
                        .font(.title.bold().monospacedDigit())
                        .foregroundStyle(isHighlighted ? tint : .primary)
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
                        .background(tint.opacity(isHovering ? 0.95 : 0.86))
                        .clipShape(Capsule())
                    Spacer()
                    Image(systemName: "arrow.right.circle.fill")
                        .font(.callout)
                        .foregroundStyle(tint)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 132, alignment: .leading)
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous)
                    .fill(isHighlighted || isHovering ? tint.opacity(0.11) : Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous)
                    .stroke(
                        isHighlighted || isHovering ? tint.opacity(0.65) : tint.opacity(0.28),
                        lineWidth: isHighlighted || isHovering ? 1.5 : 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

