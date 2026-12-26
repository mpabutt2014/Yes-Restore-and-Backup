//
//  UserManagementView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum UserManagementSheet: Identifiable {
    case createUser
    case editPermissions(AppUserAccount)
    case resetPassword(AppUserAccount)
    case changeOwnPassword
    case exportRoster
    case importRoster

    var id: String {
        switch self {
        case .createUser: return "create-user"
        case .editPermissions(let user): return "edit-permissions-\(user.id.uuidString)"
        case .resetPassword(let user): return "reset-password-\(user.id.uuidString)"
        case .changeOwnPassword: return "change-own-password"
        case .exportRoster: return "export-roster"
        case .importRoster: return "import-roster"
        }
    }
}

struct UserManagementView: View {
    @Bindable var controller: AppController

    @State private var searchText: String = ""
    @State private var activeSheet: UserManagementSheet? = nil
    @State private var deleteTargetUser: AppUserAccount? = nil
    @State private var inlineError: String? = nil
    @State private var inlineSuccess: String? = nil

    private var filteredUsers: [AppUserAccount] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return controller.auth.users }
        return controller.auth.users.filter { user in
            user.username.lowercased().contains(q)
                || user.displayName.lowercased().contains(q)
                || user.role.displayName.lowercased().contains(q)
        }
    }

    private var adminCount: Int {
        controller.auth.users.filter { $0.role == .admin }.count
    }

    private var standardCount: Int {
        controller.auth.users.filter { $0.role == .standard }.count
    }

    private var disabledCount: Int {
        controller.auth.users.filter { !$0.isActive }.count
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerRow

                if !controller.auth.isAdmin {
                    InlineNoticeBar(
                        icon: "lock.shield.fill",
                        message: "Administrator privileges are required to manage user accounts.",
                        tone: .error
                    )
                } else {
                    if let inlineError {
                        InlineNoticeBar(icon: "exclamationmark.triangle.fill", message: inlineError, tone: .error) {
                            self.inlineError = nil
                        }
                    }
                    if let inlineSuccess {
                        InlineNoticeBar(icon: "checkmark.circle.fill", message: inlineSuccess, tone: .success) {
                            self.inlineSuccess = nil
                        }
                    }

                    kpiAndSecurityRow
                    roleComparisonCard
                    accountsListCard
                }
            }
            .padding(20)
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .createUser:
                CreateUserAccountSheet(controller: controller) { created in
                    inlineError = nil
                    inlineSuccess = "Created \(created.role.displayName) account '@\(created.username)'."
                }
            case .editPermissions(let user):
                EditUserPermissionsSheet(controller: controller, user: user) { summary in
                    inlineError = nil
                    inlineSuccess = summary
                }
            case .resetPassword(let user):
                ResetUserPasswordSheet(controller: controller, user: user) {
                    inlineError = nil
                    inlineSuccess = "Password updated for '@\(user.username)'."
                }
            case .changeOwnPassword:
                ChangeOwnPasswordSheet(controller: controller) {
                    inlineError = nil
                    inlineSuccess = "Your password has been updated."
                }
            case .exportRoster:
                EncryptedRosterTransferSheet(controller: controller, mode: .export) { msg in
                    inlineError = nil
                    inlineSuccess = msg
                }
            case .importRoster:
                EncryptedRosterTransferSheet(controller: controller, mode: .importRoster) { msg in
                    inlineError = nil
                    inlineSuccess = msg
                }
            }
        }
        .alert(
            "Delete User Account?",
            isPresented: Binding(
                get: { deleteTargetUser != nil },
                set: { if !$0 { deleteTargetUser = nil } }
            ),
            presenting: deleteTargetUser
        ) { user in
            Button("Cancel", role: .cancel) { deleteTargetUser = nil }
            Button("Delete @\(user.username)", role: .destructive) {
                performDelete(user)
            }
        } message: { user in
            Text("Permanently remove '@\(user.username)' (\(user.role.displayName))? Historical audit logs will remain preserved.")
        }
    }

    private var headerTitleBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("User Management")
                .font(.largeTitle.bold())
            Text("Create technician accounts, assign Administrator or Standard User roles, and control bench access.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var headerActions: some View {
        HStack(spacing: 8) {
            Menu {
                Button {
                    activeSheet = .exportRoster
                } label: {
                    Label("Export Encrypted Roster (.yesusers)…", systemImage: "square.and.arrow.up")
                }
                Button {
                    activeSheet = .importRoster
                } label: {
                    Label("Import Roster (.yesusers)…", systemImage: "square.and.arrow.down")
                }
            } label: {
                Label("Bench Sync", systemImage: "arrow.triangle.2.circlepath.circle")
            }
            .help("Clone or sync encrypted technician accounts across multiple bench Macs")

            Button {
                activeSheet = .changeOwnPassword
            } label: {
                Label("My Password", systemImage: "key")
            }

            Button {
                activeSheet = .createUser
            } label: {
                Label("New User", systemImage: "person.badge.plus")
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private var headerRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 12) {
                headerTitleBlock
                Spacer()
                if controller.auth.isAdmin {
                    headerActions
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                headerTitleBlock
                if controller.auth.isAdmin {
                    headerActions
                }
            }
        }
    }

    private var kpiAndSecurityRow: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 12)], spacing: 12) {
            kpiCard(title: "Total Accounts", value: "\(controller.auth.users.count)", icon: "person.2.fill", tint: .blue)
            kpiCard(title: "Administrators", value: "\(adminCount)", icon: "person.badge.shield.checkmark.fill", tint: .indigo)
            kpiCard(title: "Standard Users", value: "\(standardCount)", icon: "person.fill", tint: .teal)
            kpiCard(title: "Disabled", value: "\(disabledCount)", icon: "person.slash.fill", tint: disabledCount > 0 ? .orange : .secondary)

            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Auto-Lock Idle Session", systemImage: "timer")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Picker(
                        "Inactivity Auto-Lock",
                        selection: Binding(
                            get: { controller.auth.inactivityLockMinutes },
                            set: { controller.auth.inactivityLockMinutes = $0 }
                        )
                    ) {
                        Text("Off").tag(0)
                        Text("5 minutes").tag(5)
                        Text("15 minutes").tag(15)
                        Text("30 minutes").tag(30)
                    }
                    .labelsHidden()
                    .accessibilityLabel("Inactivity Auto-Lock")
                    .pickerStyle(.menu)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }
        }
    }

    private func kpiCard(title: String, value: String, icon: String, tint: Color) -> some View {
        GroupBox {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(tint)
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(value)
                        .font(.title2.bold().monospacedDigit())
                    Text(title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(4)
        }
    }

    private var adminRoleSummary: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: AppUserRole.admin.systemImage)
                    .foregroundStyle(.indigo)
                Text("Administrator")
                    .font(.subheadline.bold())
                StatusPill(text: "Full Access", tint: .indigo)
            }
            Text("Access to all 11 sections including Backup & Images, Model Rules, Audit History, Permissions, Settings, Live Consoles, Dry-Run, and User Management.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var standardRoleSummary: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: AppUserRole.standard.systemImage)
                    .foregroundStyle(.teal)
                Text("Standard User")
                    .font(.subheadline.bold())
                StatusPill(text: "Simplified Restore", tint: .teal)
            }
            Text("Simplified 5-screen Restore layout (Dashboard, Intel TDM, Intel T2 DFU, Apple Silicon DFU, Restore Images) with built-in stage progress bars only — no Backup tools, no console output, no system settings.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var roleComparisonCard: some View {
        GroupBox {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 18) {
                    adminRoleSummary
                    Divider()
                    standardRoleSummary
                }

                VStack(alignment: .leading, spacing: 12) {
                    adminRoleSummary
                    Divider()
                    standardRoleSummary
                }
            }
            .padding(6)
        }
    }

    private var accountsListCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Text("User Accounts")
                        .font(.headline)
                    Spacer()
                    TextField("Filter by username, name, or role…", text: $searchText)
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 180, maxWidth: 260)
                }

                Divider()

                if filteredUsers.isEmpty {
                    Text("No matching user accounts.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 12)
                } else {
                    VStack(spacing: 8) {
                        ForEach(filteredUsers) { user in
                            userRow(user)
                        }
                    }
                }
            }
            .padding(8)
        }
    }

    private func userIdentityBlock(_ user: AppUserAccount, isSelf: Bool) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill((user.role == .admin ? Color.indigo : Color.teal).opacity(user.isActive ? 0.16 : 0.08))
                    .frame(width: 36, height: 36)
                Image(systemName: user.role.systemImage)
                    .foregroundStyle(user.isActive ? (user.role == .admin ? .indigo : .teal) : .secondary)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(user.effectiveDisplayName)
                        .font(.subheadline.bold())
                        .foregroundStyle(user.isActive ? .primary : .secondary)
                        .lineLimit(1)
                    Text("@\(user.username)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if isSelf {
                        StatusPill(text: "You", tint: .blue)
                    }
                    StatusPill(
                        text: user.role.shortBadge,
                        tint: user.role == .admin ? .indigo : .teal
                    )
                    if !user.isActive {
                        StatusPill(text: "Disabled", tint: .orange)
                    }
                    if user.mustChangePassword {
                        StatusPill(text: "Password Change Required", tint: .orange)
                    }
                    if user.role == .standard && user.hasCustomPermissions {
                        StatusPill(
                            text: "Custom (\(user.effectivePermissions.count)/\(AppFunctionPermission.allCases.count))",
                            tint: .purple
                        )
                    }
                    if user.role == .standard && user.hasPermission(.erasePanicLogs) {
                        StatusPill(text: "Panic Eraser", tint: .orange)
                    }
                }

                HStack(spacing: 12) {
                    Text("Created: \(user.createdAt.formatted(date: .abbreviated, time: .omitted))")
                    if let lastLogin = user.lastLoginAt {
                        Text("Last sign-in: \(lastLogin.formatted(date: .abbreviated, time: .shortened))")
                    } else {
                        Text("Last sign-in: Never")
                    }
                    if user.role == .admin {
                        Text("• Full Access (All Functions)")
                    } else if user.hasCustomPermissions {
                        let delegatedCount = user.effectivePermissions.filter { $0.category == .delegatedAdmin }.count
                        Text(delegatedCount > 0
                            ? "• Custom Access (+\(delegatedCount) delegated admin)"
                            : "• Custom Function Access")
                    } else {
                        Text("• Standard Restore Defaults")
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
        }
    }

    private func userActionsBlock(_ user: AppUserAccount, isSelf: Bool, isLastActiveAdmin: Bool) -> some View {
        HStack(spacing: 8) {
            if user.role == .standard {
                Button {
                    activeSheet = .editPermissions(user)
                } label: {
                    Label("Permissions", systemImage: "slider.horizontal.3")
                }
                .controlSize(.small)
                .help("Configure which workbenches, actions, and delegated admin tools @\(user.username) can access")
            }

            Menu {
                ForEach(AppUserRole.allCases) { role in
                    Button {
                        performRoleChange(user: user, newRole: role)
                    } label: {
                        HStack {
                            Text(role.displayName)
                            if user.role == role {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    .disabled(role == user.role || (isLastActiveAdmin && role != .admin))
                }
            } label: {
                Text(user.role.displayName)
                    .font(.caption)
            }
            .frame(width: 124)
            .disabled(isLastActiveAdmin)
            .help(isLastActiveAdmin ? "Cannot demote the last active Administrator" : "Change user role")
            .accessibilityLabel("Role for \(user.username)")

            Button("Reset Password") {
                activeSheet = .resetPassword(user)
            }
            .controlSize(.small)

            Button(user.isActive ? "Disable" : "Enable") {
                performToggleActive(user: user)
            }
            .controlSize(.small)
            .disabled(isSelf || (user.isActive && isLastActiveAdmin))
            .help(isSelf ? "You cannot disable your own account" : (isLastActiveAdmin ? "Cannot disable the last active Administrator" : ""))

            Button(role: .destructive) {
                deleteTargetUser = user
            } label: {
                Image(systemName: "trash")
            }
            .controlSize(.small)
            .disabled(isSelf || isLastActiveAdmin)
            .help(isSelf ? "You cannot delete your own account" : (isLastActiveAdmin ? "Cannot delete the last active Administrator" : "Delete user account"))
            .accessibilityLabel("Delete \(user.username)")
        }
    }

    private func userRow(_ user: AppUserAccount) -> some View {
        let isSelf = controller.auth.currentUser?.id == user.id
        let isLastActiveAdmin = user.role == .admin && user.isActive && controller.auth.activeAdminCount <= 1

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                userIdentityBlock(user, isSelf: isSelf)
                Spacer(minLength: 8)
                userActionsBlock(user, isSelf: isSelf, isLastActiveAdmin: isLastActiveAdmin)
            }

            VStack(alignment: .leading, spacing: 8) {
                userIdentityBlock(user, isSelf: isSelf)
                HStack {
                    Spacer(minLength: 0)
                    userActionsBlock(user, isSelf: isSelf, isLastActiveAdmin: isLastActiveAdmin)
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                .fill(Color.primary.opacity(0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                .stroke(Color.primary.opacity(0.07), lineWidth: 1)
        )
    }

    private func performRoleChange(user: AppUserAccount, newRole: AppUserRole) {
        do {
            try controller.auth.updateUserRole(userID: user.id, newRole: newRole)
            controller.enforceRoleNavigation()
            inlineError = nil
            inlineSuccess = "Updated '@\(user.username)' to \(newRole.displayName)."
        } catch {
            inlineError = error.localizedDescription
        }
    }

    private func performToggleActive(user: AppUserAccount) {
        do {
            try controller.auth.setUserActive(userID: user.id, isActive: !user.isActive)
            inlineError = nil
            inlineSuccess = "\(!user.isActive ? "Enabled" : "Disabled") account '@\(user.username)'."
        } catch {
            inlineError = error.localizedDescription
        }
    }

    private func performDelete(_ user: AppUserAccount) {
        do {
            try controller.auth.deleteUser(userID: user.id)
            deleteTargetUser = nil
            inlineError = nil
            inlineSuccess = "Deleted account '@\(user.username)'."
        } catch {
            deleteTargetUser = nil
            inlineError = error.localizedDescription
        }
    }
}

private struct CreateUserAccountSheet: View {
    @Bindable var controller: AppController
    let onCreated: (AppUserAccount) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var username: String = ""
    @State private var displayName: String = ""
    @State private var role: AppUserRole = .standard
    @State private var password: String = ""
    @State private var confirmPassword: String = ""
    @State private var forceChangeOnFirstLogin: Bool = true
    @State private var customizePermissions: Bool = false
    @State private var selectedPermissions: Set<AppFunctionPermission> = AppFunctionPermission.standardDefaults
    @State private var errorText: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "person.badge.plus")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Create User Account")
                        .font(.headline)
                    Text("Add a new technician or administrator to Yes Restore & Backup.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let errorText {
                InlineNoticeBar(icon: "exclamationmark.triangle.fill", message: errorText, tone: .error)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Form {
                        TextField("Username (e.g. tech01)", text: $username)
                        TextField("Display Name (optional)", text: $displayName)
                        Picker("Role", selection: $role) {
                            Text("Standard User (Customizable Functions)").tag(AppUserRole.standard)
                            Text("Administrator (Full Access)").tag(AppUserRole.admin)
                        }
                        SecureField("Temporary / Initial Password (min 6 chars)", text: $password)
                        SecureField("Confirm Password", text: $confirmPassword)
                        Toggle("Require user to set a new password on first login", isOn: $forceChangeOnFirstLogin)
                        if role == .standard {
                            Toggle("Customize allowed functions for this technician", isOn: $customizePermissions)
                        }
                    }
                    .formStyle(.grouped)

                    if role == .standard && customizePermissions {
                        FunctionPermissionPickerView(selectedPermissions: $selectedPermissions)
                    }
                }
            }
            .frame(maxHeight: customizePermissions && role == .standard ? 460 : 280)

            HStack {
                Spacer()
                Button("Cancel") {
                    clearSensitiveFields()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Create Account") {
                    do {
                        let customSet: Set<AppFunctionPermission>? = {
                            guard role == .standard && customizePermissions else { return nil }
                            return selectedPermissions == AppFunctionPermission.standardDefaults ? nil : selectedPermissions
                        }()
                        let created = try controller.auth.createUser(
                            username: username,
                            displayName: displayName,
                            password: password,
                            confirmPassword: confirmPassword,
                            role: role,
                            mustChangePassword: forceChangeOnFirstLogin,
                            customPermissions: customSet
                        )
                        clearSensitiveFields()
                        onCreated(created)
                        dismiss()
                    } catch {
                        errorText = error.localizedDescription
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty || confirmPassword.isEmpty)
            }
        }
        .padding(20)
        .frame(width: customizePermissions && role == .standard ? 600 : 480)
        .onDisappear {
            clearSensitiveFields()
        }
    }

    private func clearSensitiveFields() {
        password = ""
        confirmPassword = ""
    }
}

private struct EditUserPermissionsSheet: View {
    @Bindable var controller: AppController
    let user: AppUserAccount
    let onSaved: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedPermissions: Set<AppFunctionPermission>
    @State private var errorText: String? = nil

    init(
        controller: AppController,
        user: AppUserAccount,
        onSaved: @escaping (String) -> Void
    ) {
        self.controller = controller
        self.user = user
        self.onSaved = onSaved
        _selectedPermissions = State(initialValue: user.effectivePermissions)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "slider.horizontal.3")
                    .font(.title2)
                    .foregroundStyle(.purple)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Function Permissions — @\(user.username)")
                        .font(.headline)
                    Text("Choose exactly which workbenches, actions, and delegated admin tools \(user.effectiveDisplayName) can access. User Management remains Administrator-only.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let errorText {
                InlineNoticeBar(icon: "exclamationmark.triangle.fill", message: errorText, tone: .error)
            }

            ScrollView {
                FunctionPermissionPickerView(selectedPermissions: $selectedPermissions)
            }
            .frame(maxHeight: 460)

            HStack {
                Button("Reset to Standard Defaults") {
                    selectedPermissions = AppFunctionPermission.standardDefaults
                }
                .disabled(selectedPermissions == AppFunctionPermission.standardDefaults)

                Spacer()

                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)

                Button("Save Permissions") {
                    do {
                        let stored: Set<AppFunctionPermission>? =
                            (selectedPermissions == AppFunctionPermission.standardDefaults) ? nil : selectedPermissions
                        try controller.auth.updateUserPermissions(userID: user.id, permissions: stored)
                        controller.enforceRoleNavigation()
                        let msg = stored == nil
                            ? "Reset '@\(user.username)' to Standard Bench Tech defaults."
                            : "Updated custom permissions for '@\(user.username)' (\(selectedPermissions.count)/\(AppFunctionPermission.allCases.count) functions enabled)."
                        onSaved(msg)
                        dismiss()
                    } catch {
                        errorText = error.localizedDescription
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 620)
    }
}

private struct FunctionPermissionPickerView: View {
    @Binding var selectedPermissions: Set<AppFunctionPermission>

    private func toggleBinding(for permission: AppFunctionPermission) -> Binding<Bool> {
        Binding(
            get: { selectedPermissions.contains(permission) },
            set: { isOn in
                if isOn {
                    selectedPermissions.insert(permission)
                } else {
                    selectedPermissions.remove(permission)
                }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("Quick Presets", systemImage: "sparkles")
                            .font(.subheadline.bold())
                        Spacer()
                        Text("\(selectedPermissions.count) / \(AppFunctionPermission.allCases.count) enabled")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 8)], spacing: 8) {
                        ForEach(AppUserPermissionPreset.allCases) { preset in
                            let isActive = selectedPermissions == preset.permissions
                            Button {
                                selectedPermissions = preset.permissions
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 4) {
                                        Text(preset.displayName)
                                            .font(.caption.bold())
                                            .lineLimit(1)
                                        Spacer(minLength: 4)
                                        if isActive {
                                            Image(systemName: "checkmark.circle.fill")
                                                .foregroundStyle(.green)
                                                .font(.caption)
                                        }
                                    }
                                    Text(preset.subtitle)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                                .background(
                                    RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous)
                                        .fill(isActive ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.03))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous)
                                        .stroke(isActive ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.1), lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(4)
            }

            ForEach(AppPermissionCategory.allCases) { category in
                let items = AppFunctionPermission.permissions(in: category)
                let enabledInCat = items.filter { selectedPermissions.contains($0) }.count
                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label(category.rawValue, systemImage: category.systemImage)
                                .font(.subheadline.bold())
                            Spacer()
                            Text("\(enabledInCat)/\(items.count)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Button("All") {
                                selectedPermissions.formUnion(items)
                            }
                            .controlSize(.mini)
                            Button("None") {
                                selectedPermissions.subtract(items)
                            }
                            .controlSize(.mini)
                        }

                        Divider()

                        ForEach(items) { permission in
                            Toggle(isOn: toggleBinding(for: permission)) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(permission.displayName)
                                            .font(.callout.weight(.medium))
                                        if permission == .erasePanicLogs {
                                            StatusPill(text: "Admin-Only Default", tint: .orange)
                                        } else if permission.category == .delegatedAdmin {
                                            StatusPill(text: "Delegated Admin", tint: .indigo)
                                        }
                                    }
                                    Text(permission.detailDescription)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .toggleStyle(.checkbox)
                        }
                    }
                    .padding(4)
                }
            }
        }
    }
}

private struct ResetUserPasswordSheet: View {
    @Bindable var controller: AppController
    let user: AppUserAccount
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var newPassword: String = ""
    @State private var confirmPassword: String = ""
    @State private var forceChangeOnNextLogin: Bool = true
    @State private var errorText: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Reset Password for @\(user.username)")
                .font(.headline)

            if let errorText {
                InlineNoticeBar(icon: "exclamationmark.triangle.fill", message: errorText, tone: .error)
            }

            Form {
                SecureField("New Password (min 6 chars)", text: $newPassword)
                SecureField("Confirm New Password", text: $confirmPassword)
                Toggle("Require password change on next login", isOn: $forceChangeOnNextLogin)
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Cancel") {
                    clearSensitiveFields()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Save Password") {
                    do {
                        try controller.auth.resetUserPassword(
                            userID: user.id,
                            newPassword: newPassword,
                            confirmPassword: confirmPassword,
                            forceChangeOnNextLogin: forceChangeOnNextLogin
                        )
                        clearSensitiveFields()
                        onSaved()
                        dismiss()
                    } catch {
                        errorText = error.localizedDescription
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(newPassword.isEmpty || confirmPassword.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 430)
        .onDisappear {
            clearSensitiveFields()
        }
    }

    private func clearSensitiveFields() {
        newPassword = ""
        confirmPassword = ""
    }
}

struct ChangeOwnPasswordSheet: View {
    @Bindable var controller: AppController
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var currentPassword: String = ""
    @State private var newPassword: String = ""
    @State private var confirmPassword: String = ""
    @State private var errorText: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Change Your Password")
                .font(.headline)

            if let errorText {
                InlineNoticeBar(icon: "exclamationmark.triangle.fill", message: errorText, tone: .error)
            }

            Form {
                SecureField("Current Password", text: $currentPassword)
                SecureField("New Password (min 6 chars)", text: $newPassword)
                SecureField("Confirm New Password", text: $confirmPassword)
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Cancel") {
                    clearSensitiveFields()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Update Password") {
                    do {
                        try controller.auth.changeOwnPassword(
                            currentPassword: currentPassword,
                            newPassword: newPassword,
                            confirmPassword: confirmPassword
                        )
                        clearSensitiveFields()
                        onSaved()
                        dismiss()
                    } catch {
                        errorText = error.localizedDescription
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(currentPassword.isEmpty || newPassword.isEmpty || confirmPassword.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 430)
        .onDisappear {
            clearSensitiveFields()
        }
    }

    private func clearSensitiveFields() {
        currentPassword = ""
        newPassword = ""
        confirmPassword = ""
    }
}

private struct EncryptedRosterTransferSheet: View {
    enum Mode {
        case export
        case importRoster
    }

    @Bindable var controller: AppController
    let mode: Mode
    let onSuccess: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var passphrase: String = ""
    @State private var confirmPassphrase: String = ""
    @State private var replaceExisting: Bool = false
    @State private var selectedImportURL: URL? = nil
    @State private var errorText: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(
                mode == .export ? "Export Encrypted User Roster (.yesusers)" : "Import Encrypted User Roster (.yesusers)",
                systemImage: mode == .export ? "lock.doc.fill" : "square.and.arrow.down.on.square.fill"
            )
            .font(.headline)

            Text(
                mode == .export
                    ? "Encrypts all \(controller.auth.users.count) user accounts with AES-256-GCM so you can safely copy them onto other workshop bench Macs."
                    : "Decrypts a .yesusers roster file and re-seals all imported accounts with this Mac's local Keychain HMAC key."
            )
            .font(.caption)
            .foregroundStyle(.secondary)

            if let errorText {
                InlineNoticeBar(icon: "exclamationmark.triangle.fill", message: errorText, tone: .error)
            }

            Form {
                if mode == .importRoster {
                    HStack {
                        Text(selectedImportURL?.lastPathComponent ?? "No file selected")
                            .font(.callout)
                            .foregroundStyle(selectedImportURL == nil ? .secondary : .primary)
                            .lineLimit(1)
                        Spacer()
                        Button("Choose .yesusers…") {
                            chooseImportFile()
                        }
                    }
                }

                SecureField("Transfer Passphrase (min 6 chars)", text: $passphrase)
                if mode == .export {
                    SecureField("Confirm Transfer Passphrase", text: $confirmPassphrase)
                } else {
                    Toggle("Replace existing non-current accounts (instead of merging)", isOn: $replaceExisting)
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Cancel") {
                    clearSensitiveFields()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button(mode == .export ? "Export .yesusers…" : "Import Roster") {
                    performTransfer()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(
                    passphrase.count < 6
                        || (mode == .export && confirmPassphrase != passphrase)
                        || (mode == .importRoster && selectedImportURL == nil)
                )
            }
        }
        .padding(20)
        .frame(width: 470)
        .onDisappear {
            clearSensitiveFields()
        }
    }

    private func clearSensitiveFields() {
        passphrase = ""
        confirmPassphrase = ""
    }

    private func chooseImportFile() {
        let panel = NSOpenPanel()
        panel.title = "Choose Encrypted User Roster (.yesusers)"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let ut = UTType(filenameExtension: "yesusers") {
            panel.allowedContentTypes = [ut, .json]
        }
        if panel.runModal() == .OK {
            selectedImportURL = panel.url
            errorText = nil
        }
    }

    private func performTransfer() {
        errorText = nil
        switch mode {
        case .export:
            guard passphrase == confirmPassphrase else {
                errorText = "Passphrases do not match."
                return
            }
            do {
                let encryptedData = try controller.auth.exportEncryptedRoster(passphrase: passphrase)
                let panel = NSSavePanel()
                panel.title = "Save Encrypted User Roster"
                panel.nameFieldStringValue = "YesRestoreBackup-Users.yesusers"
                if let ut = UTType(filenameExtension: "yesusers") {
                    panel.allowedContentTypes = [ut]
                }
                guard panel.runModal() == .OK, let destURL = panel.url else { return }
                try encryptedData.write(to: destURL, options: .atomic)
                clearSensitiveFields()
                onSuccess("Exported \(controller.auth.users.count) encrypted user account(s) to '\(destURL.lastPathComponent)'.")
                dismiss()
            } catch {
                errorText = error.localizedDescription
            }

        case .importRoster:
            guard let url = selectedImportURL else {
                errorText = "Select a .yesusers roster file first."
                return
            }
            do {
                let data = try Data(contentsOf: url)
                let summary = try controller.auth.importEncryptedRoster(
                    from: data,
                    passphrase: passphrase,
                    replaceExisting: replaceExisting
                )
                clearSensitiveFields()
                onSuccess("Roster imported: \(summary.importedCount) added, \(summary.updatedCount) updated, \(summary.skippedCount) skipped (\(summary.totalUsersAfterImport) total accounts).")
                dismiss()
            } catch {
                errorText = error.localizedDescription
            }
        }
    }
}
