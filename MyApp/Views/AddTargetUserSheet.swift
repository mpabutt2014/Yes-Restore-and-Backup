//
//  AddTargetUserSheet.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//
//  Ultra-simple, non-destructive Target Disk Mode sheet for provisioning a local
//  macOS Administrator account (default: admin / hello) without erasing the drive.
//

import SwiftUI

struct AddTargetUserSheet: View {
    @Bindable var controller: AppController
    let targetDisks: [ConnectedDiskInfo]
    let isDryRun: Bool
    let defaultAutoEject: Bool
    let onConfirm: (TargetUserProvisioningConfig, [ConnectedDiskInfo]) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var snapshotDisks: [ConnectedDiskInfo]
    @State private var config: TargetUserProvisioningConfig
    @State private var showPassword: Bool = false
    @State private var fullNameManuallyEdited: Bool = false
    @State private var showMoreOptions: Bool = false

    private struct LiveDiskStatus: Identifiable {
        let disk: ConnectedDiskInfo
        let isBusy: Bool
        let isDisconnected: Bool
        let isLocked: Bool

        var id: String { disk.id }
        var isEligible: Bool { !isBusy && !isDisconnected && !isLocked && disk.isTDMTargetAllowed }
    }

    init(
        controller: AppController,
        targetDisks: [ConnectedDiskInfo],
        isDryRun: Bool,
        defaultAutoEject: Bool,
        onConfirm: @escaping (TargetUserProvisioningConfig, [ConnectedDiskInfo]) -> Void
    ) {
        self.controller = controller
        self.targetDisks = targetDisks
        self.isDryRun = isDryRun
        self.defaultAutoEject = defaultAutoEject
        self.onConfirm = onConfirm

        _snapshotDisks = State(initialValue: targetDisks)
        var initial = TargetUserProvisioningConfig.defaultPreset
        initial.autoEject = defaultAutoEject
        _config = State(initialValue: initial)
    }

    private static func derivedFullName(forUsername username: String) -> String {
        let cleaned = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "Admin" }
        return cleaned.prefix(1).uppercased() + cleaned.dropFirst()
    }

    /// Custom binding for Full Name that tracks manual edits ONLY on direct user input
    /// in this TextField, preventing programmatic username->fullName syncs from locking
    /// the field after a single character when "More Options" is expanded (H-34).
    private var fullNameBinding: Binding<String> {
        Binding(
            get: { config.fullName },
            set: { newValue in
                config.fullName = newValue
                let derived = Self.derivedFullName(forUsername: config.username)
                fullNameManuallyEdited = !newValue.isEmpty && newValue != derived
            }
        )
    }

    private var liveDiskStatuses: [LiveDiskStatus] {
        snapshotDisks.map { snapshot in
            if let live = controller.connectedDisks.first(where: { $0.id == snapshot.id }) {
                return LiveDiskStatus(
                    disk: live,
                    isBusy: controller.runningTargetDiskIDs.contains(live.id),
                    isDisconnected: false,
                    isLocked: live.isFileVaultLocked
                )
            }
            return LiveDiskStatus(
                disk: snapshot,
                isBusy: controller.runningTargetDiskIDs.contains(snapshot.id),
                isDisconnected: true,
                isLocked: snapshot.isFileVaultLocked
            )
        }
    }

    /// Re-verifies target disks live against `controller.connectedDisks` and `controller.runningTargetDiskIDs` (M-26).
    private var eligibleLiveDisks: [ConnectedDiskInfo] {
        liveDiskStatuses.filter(\.isEligible).map(\.disk)
    }

    private var busyDiskCount: Int {
        liveDiskStatuses.filter(\.isBusy).count
    }

    private var unavailableDiskCount: Int {
        liveDiskStatuses.filter { !$0.isEligible }.count
    }

    private var validationError: String? {
        OfflineUserHashGenerator.validate(config: config)
    }

    private var isDefaultCredentials: Bool {
        config.normalizedUsername == "admin" && config.password == "hello" && config.isAdmin
    }

    private var primaryButtonTitle: String {
        let user = config.normalizedUsername.isEmpty ? "admin" : config.normalizedUsername
        let ready = eligibleLiveDisks
        if isDryRun {
            return ready.count > 1
                ? "Simulate Add '\(user)' (\(ready.count) Disks)"
                : "Simulate Add '\(user)'"
        }
        if ready.count == 1, let disk = ready.first {
            return "Add '\(user)' to \(disk.deviceIdentifier)"
        }
        return "Add '\(user)' to \(ready.count) Disks"
    }

    var body: some View {
        VStack(spacing: 0) {
            headerSection
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    safetyAndTargetsSection
                    credentialsCard
                    behaviorOptionsCard
                    conflictPolicyCard
                    moreOptionsDisclosure
                    secureTokenFootnote
                }
                .padding(18)
            }
            Divider()
            footerSection
        }
        .frame(width: 540)
        .frame(minHeight: 520, idealHeight: 620, maxHeight: 720)
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                    .fill(Color.indigo.opacity(0.14))
                    .frame(width: 38, height: 38)
                Image(systemName: "person.badge.plus")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.indigo)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text("Add Local macOS User")
                        .font(.headline)
                    StatusPill(text: "Non-Destructive", icon: "checkmark.shield.fill", tint: .green)
                    if isDryRun {
                        StatusPill(text: "DRY-RUN", icon: "wand.and.stars", tint: .orange)
                    }
                }
                Text("Adds a ready-to-login account to the selected drive without erasing macOS or files.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    // MARK: - Target Summary & Non-Destructive Guarantee

    private var safetyAndTargetsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            InlineNoticeBar(
                icon: "checkmark.shield.fill",
                message: "Zero Erase Guarantee — macOS, apps, and all existing user files stay completely untouched.",
                tone: .success
            )

            if unavailableDiskCount > 0 {
                let msg: String = {
                    if eligibleLiveDisks.isEmpty {
                        return busyDiskCount > 0
                            ? "All selected target drives are currently busy with an active operation. Wait for active jobs to finish before adding a user."
                            : "None of the selected target drives are currently available and unlocked."
                    }
                    return "\(unavailableDiskCount) selected drive\(unavailableDiskCount == 1 ? "" : "s") became busy or unavailable and will be skipped (\(eligibleLiveDisks.count) ready)."
                }()
                InlineNoticeBar(
                    icon: "exclamationmark.triangle.fill",
                    message: msg,
                    tint: eligibleLiveDisks.isEmpty ? .red : .orange
                )
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(liveDiskStatuses.count == 1 ? "Selected Target Drive" : "Selected Target Drives (\(eligibleLiveDisks.count)/\(liveDiskStatuses.count) Ready)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                ForEach(liveDiskStatuses) { entry in
                    let disk = entry.disk
                    HStack(spacing: 8) {
                        Image(systemName: entry.isBusy
                              ? "arrow.triangle.2.circlepath.circle.fill"
                              : (entry.isEligible ? "externaldrive.fill.badge.checkmark" : "externaldrive.badge.xmark"))
                            .font(.caption)
                            .foregroundStyle(entry.isBusy ? .orange : (entry.isEligible ? .indigo : .red))
                        Text(disk.deviceNode)
                            .font(.caption.monospaced().weight(.semibold))
                        Text("• \(disk.mediaName) (\(disk.formattedSize))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        if entry.isBusy {
                            StatusPill(text: "Busy", icon: "arrow.triangle.2.circlepath", tint: .orange)
                        } else if entry.isDisconnected {
                            StatusPill(text: "Disconnected", icon: "cable.connector.slash", tint: .red)
                        } else if entry.isLocked {
                            StatusPill(text: "FileVault Locked", icon: "lock.fill", tint: .red)
                        } else if !disk.isTDMTargetAllowed {
                            StatusPill(text: "Protected", icon: "lock.shield.fill", tint: .orange)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous)
                            .fill(entry.isBusy ? Color.orange.opacity(0.08) : Color.primary.opacity(0.04))
                    )
                }
            }
        }
    }

    // MARK: - Credentials Card (Pre-filled admin / hello)

    private var credentialsCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("Account Login", systemImage: "person.crop.circle.badge.checkmark")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    if !isDefaultCredentials {
                        Button("Reset to admin / hello") {
                            config.username = "admin"
                            config.fullName = "Admin"
                            config.password = "hello"
                            config.isAdmin = true
                            fullNameManuallyEdited = false
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                    } else {
                        StatusPill(text: "Default: admin / hello", tint: .indigo)
                    }
                }

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Username")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        TextField("admin", text: $config.username)
                            .textFieldStyle(.roundedBorder)
                            .font(.body.monospaced())
                            .onChange(of: config.username) { _, newValue in
                                if !fullNameManuallyEdited {
                                    config.fullName = Self.derivedFullName(forUsername: newValue)
                                }
                            }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Password")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            Group {
                                if showPassword {
                                    TextField("hello", text: $config.password)
                                        .font(.body.monospaced())
                                } else {
                                    SecureField("hello", text: $config.password)
                                        .font(.body.monospaced())
                                }
                            }
                            .textFieldStyle(.roundedBorder)

                            Button {
                                showPassword.toggle()
                            } label: {
                                Image(systemName: showPassword ? "eye.slash.fill" : "eye.fill")
                                    .frame(width: 22, height: 22)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityLabel(showPassword ? "Hide password" : "Show password")
                            .help(showPassword ? "Hide password" : "Show password")
                        }
                    }
                }

                if let error = validationError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .padding(6)
        }
    }

    // MARK: - Essential Toggles

    private var behaviorOptionsCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Text("Quick Settings")
                    .font(.subheadline.weight(.semibold))

                Toggle(isOn: $config.isAdmin) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Administrator Account (Full Admin & sudo)")
                            .font(.subheadline.weight(.medium))
                        Text("Adds '\(config.normalizedUsername.isEmpty ? "admin" : config.normalizedUsername)' to the macOS admin group.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)

                Divider()

                Toggle(isOn: $config.skipSetupAssistant) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Skip 'Hello' Setup Assistant (.AppleSetupDone)")
                            .font(.subheadline.weight(.medium))
                        Text("Mac boots straight to the Login Window ready for '\(config.normalizedUsername.isEmpty ? "admin" : config.normalizedUsername)' instead of showing Setup Assistant.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)
            }
            .padding(6)
        }
    }

    // MARK: - Conflict Policy (Both Options Clear & Clickable)

    private var conflictPolicyCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Text("If '\(config.normalizedUsername.isEmpty ? "admin" : config.normalizedUsername)' Already Exists on the Drive")
                    .font(.subheadline.weight(.semibold))

                ForEach(TargetUserConflictPolicy.allCases) { policy in
                    conflictOptionRow(policy: policy)
                }
            }
            .padding(6)
        }
    }

    private func conflictOptionRow(policy: TargetUserConflictPolicy) -> some View {
        let isSelected = config.conflictPolicy == policy
        return Button {
            config.conflictPolicy = policy
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .font(.body)
                    .foregroundStyle(isSelected ? Color.indigo : Color.secondary)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2) {
                    Text(policy.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    Text(policy.descriptionText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous)
                    .fill(isSelected ? Color.indigo.opacity(0.10) : Color.primary.opacity(0.03))
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous)
                    .stroke(isSelected ? Color.indigo.opacity(0.45) : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - Progressive Disclosure (More Options)

    private var moreOptionsDisclosure: some View {
        DisclosureGroup("More Options (Full Name, Hidden Account, Eject)", isExpanded: $showMoreOptions) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Text("Full Name")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 90, alignment: .leading)
                    TextField("Admin", text: fullNameBinding)
                        .textFieldStyle(.roundedBorder)
                }

                Toggle(isOn: $config.hideFromLoginWindow) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Hide User from Login Window")
                            .font(.caption.weight(.medium))
                        Text("Sets IsHidden=1 so the account stays hidden on the standard login screen.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.checkbox)

                Toggle(isOn: $config.autoEject) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Auto-Eject Target Disk When Finished")
                            .font(.caption.weight(.medium))
                        Text("Safely unmounts the TDM drive automatically once verified.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.checkbox)
            }
            .padding(.top, 8)
            .padding(.horizontal, 4)
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                .fill(Color.primary.opacity(0.03))
        )
    }

    // MARK: - Security & SecureToken Footnote

    private var secureTokenFootnote: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "lock.shield")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 1)
            Text("Password is hashed locally with Apple PBKDF2-SHA512 and never logged in plaintext. Works immediately for macOS login & full Admin on unlocked/non-FileVault drives (offline accounts do not receive an APFS SecureToken for pre-boot FileVault unlock).")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 4)
    }

    // MARK: - Footer

    private var footerSection: some View {
        HStack(spacing: 10) {
            Button("Cancel", role: .cancel) {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)

            Spacer()

            Button {
                let readyDisks = eligibleLiveDisks
                guard !readyDisks.isEmpty else { return }
                let finalConfig = config
                dismiss()
                onConfirm(finalConfig, readyDisks)
            } label: {
                Label(primaryButtonTitle, systemImage: "person.badge.plus")
            }
            .buttonStyle(.borderedProminent)
            .tint(isDryRun ? .orange : .indigo)
            .disabled(validationError != nil || eligibleLiveDisks.isEmpty)
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }
}
