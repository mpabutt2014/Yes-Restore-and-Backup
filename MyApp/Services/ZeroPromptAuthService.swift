//
//  ZeroPromptAuthService.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import Darwin
import Foundation

nonisolated enum ZeroPromptStatus: Equatable, Sendable {
    case active
    case notInstalled
    case misconfigured(String)

    var isActive: Bool {
        if case .active = self { return true }
        return false
    }
}

/// Manages one-time administrator setup so technicians never face repeated password prompts
/// during Target Disk Mode restores, backups, VDM DFU restarts, Content Cache toggles, or OOBE cleanup.
///
/// Security model:
/// - Installs a root-owned (`root:wheel`, `0755`) whitelist-only runner at
///   `/Library/PrivilegedHelperTools/com.muzammal.yes-restore-backup.runner`.
/// - Installs a `visudo -cf` verified rule at `/etc/sudoers.d/yes-restore-backup` (`root:wheel`, `0440`)
///   granting `NOPASSWD` ONLY to that exact runner binary for the current macOS admin account.
/// - Because the app invokes `/usr/bin/sudo -n <runner>` directly as a child process (bypassing
///   `com.apple.authtrampoline`), macOS preserves `Yes Restore & Backup.app` as the TCC Responsible
///   Process so Full Disk Access is inherited automatically with zero popups.
nonisolated enum ZeroPromptAuthService {
    static let runnerDirectory = "/Library/PrivilegedHelperTools"
    static let runnerPath = "/Library/PrivilegedHelperTools/com.muzammal.yes-restore-backup.runner"
    static let sudoersPath = "/etc/sudoers.d/yes-restore-backup"
    static let pingToken = "YES_ROOT_RUNNER_OK_V1"

    /// Validates a POSIX username for safe inclusion in `/etc/sudoers.d/`.
    static func isValidPosixUsername(_ username: String) -> Bool {
        guard !username.isEmpty, username.count <= 64 else { return false }
        return username.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil
    }

    /// Generates the strictly scoped sudoers rule for `username`.
    static func sudoersRuleContent(forUsername username: String) -> String {
        """
        # Yes Restore & Backup — One-Time Zero-Prompt Privileged Runner
        # Developed by Muhammad Muzammal Ashraf
        # Grants passwordless root ONLY to the whitelisted root-owned runner below.
        Defaults!\(runnerPath) !requiretty
        \(username) ALL=(root) NOPASSWD: \(runnerPath)
        """ + "\n"
    }

    /// Generates the root-owned whitelist-only runner script.
    static func runnerScriptContent() -> String {
        #"""
        #!/bin/zsh -f
        # ==============================================================================
        # Yes Restore & Backup — Whitelisted Root Runner (Zero-Prompt Access)
        # Developed by Muhammad Muzammal Ashraf
        # ==============================================================================
        set -euo pipefail
        export PATH="/usr/sbin:/usr/bin:/sbin:/bin"

        MODE="${1:-}"
        [[ -z "$MODE" ]] && { echo "ERROR: Missing runner mode." >&2; exit 126; }
        shift

        reject_path_traversal() {
            local p="$1"
            if [[ -z "$p" || "$p" == *".."* || "$p" != /* ]]; then
                echo "ERROR: Rejected unsafe path: $p" >&2
                exit 126
            fi
        }

        validate_temp_script() {
            local p="$1"
            local expected_prefix="$2"
            reject_path_traversal "$p"
            if [[ ! -f "$p" || -L "$p" ]]; then
                echo "ERROR: Runner script missing or symlink: $p" >&2
                exit 126
            fi
            local dir_name
            dir_name="$(/usr/bin/basename "$(/usr/bin/dirname "$p")")"
            if [[ "$dir_name" != ${expected_prefix}* ]]; then
                echo "ERROR: Runner script parent directory not whitelisted: $dir_name" >&2
                exit 126
            fi
            case "$p" in
                /var/folders/*|/private/var/folders/*|/tmp/*|/private/tmp/*)
                    ;;
                *)
                    echo "ERROR: Runner script outside temporary directory: $p" >&2
                    exit 126
                    ;;
            esac
            if [[ -n "${SUDO_UID:-}" ]]; then
                local owner_uid
                owner_uid="$(/usr/bin/stat -f '%u' "$p" 2>/dev/null || echo "")"
                if [[ "$owner_uid" != "$SUDO_UID" && "$owner_uid" != "0" ]]; then
                    echo "ERROR: Runner script owner mismatch (expected $SUDO_UID, got $owner_uid)." >&2
                    exit 126
                fi
            fi
        }

        case "$MODE" in
            --ping)
                echo "YES_ROOT_RUNNER_OK_V1"
                exit 0
                ;;

            --engine)
                SCRIPT_PATH="${1:-}"
                shift || true
                reject_path_traversal "$SCRIPT_PATH"
                if [[ "$(/usr/bin/basename "$SCRIPT_PATH")" != "macdeploy.sh" || ! -f "$SCRIPT_PATH" || -L "$SCRIPT_PATH" ]]; then
                    echo "ERROR: Only bundled macdeploy.sh is allowed in --engine mode." >&2
                    exit 126
                fi
                exec /bin/zsh -f "$SCRIPT_PATH" "$@"
                ;;

            --runner-script)
                RUNNER_SCRIPT="${1:-}"
                shift || true
                validate_temp_script "$RUNNER_SCRIPT" "YesRestore"
                exec /bin/zsh -f "$RUNNER_SCRIPT" "$@"
                ;;

            --vdm)
                HELPER_PATH="${1:-}"
                shift || true
                reject_path_traversal "$HELPER_PATH"
                if [[ "$(/usr/bin/basename "$HELPER_PATH")" != "yes-vdm-helper" || ! -x "$HELPER_PATH" || -L "$HELPER_PATH" ]]; then
                    echo "ERROR: Only yes-vdm-helper is allowed in --vdm mode." >&2
                    exit 126
                fi
                exec "$HELPER_PATH" "$@"
                ;;

            --efi-embed)
                HELPER_PATH="${1:-}"
                shift || true
                reject_path_traversal "$HELPER_PATH"
                if [[ "$(/usr/bin/basename "$HELPER_PATH")" != "yes-apfs-efi-embed" || ! -x "$HELPER_PATH" || -L "$HELPER_PATH" ]]; then
                    echo "ERROR: Only yes-apfs-efi-embed is allowed in --efi-embed mode." >&2
                    exit 126
                fi
                exec "$HELPER_PATH" "$@"
                ;;

            --asset-cache)
                ACTION="${1:-}"
                shift || true
                case "$ACTION" in
                    activate|deactivate|status|settings|isActivated|canActivate|reloadSettings|flushSharedCache)
                        exec /usr/bin/AssetCacheManagerUtil "$ACTION"
                        ;;
                    enable-tb-bridge)
                        /usr/bin/defaults write /Library/Preferences/com.apple.AssetCache.plist LocalSubnetsOnly -bool false
                        exec /usr/bin/AssetCacheManagerUtil reloadSettings
                        ;;
                    moveCacheTo)
                        TARGET_DIR="${1:-}"
                        reject_path_traversal "$TARGET_DIR"
                        /bin/mkdir -p "$TARGET_DIR"
                        exec /usr/bin/AssetCacheManagerUtil moveCacheTo "$TARGET_DIR"
                        ;;
                    *)
                        echo "ERROR: Disallowed AssetCacheManagerUtil action: $ACTION" >&2
                        exit 126
                        ;;
                esac
                ;;

            --self-uninstall)
                /bin/rm -f "/etc/sudoers.d/yes-restore-backup"
                /bin/rm -f "/Library/PrivilegedHelperTools/com.muzammal.yes-restore-backup.runner"
                echo "YES_ROOT_RUNNER_UNINSTALLED"
                exit 0
                ;;

            *)
                echo "ERROR: Unsupported runner mode: $MODE" >&2
                exit 126
                ;;
        esac
        """# + "\n"
    }

    /// Evaluates whether One-Time Zero-Prompt Access is installed, root-owned, and actively working
    /// via a non-interactive `/usr/bin/sudo -n <runner> --ping` check (never prompts the user).
    static func evaluateStatus() -> ZeroPromptStatus {
        let fm = FileManager.default
        guard fm.fileExists(atPath: runnerPath) else {
            return .notInstalled
        }
        guard fm.isExecutableFile(atPath: runnerPath) else {
            return .misconfigured("Privileged runner is missing executable permissions.")
        }
        if let attrs = try? fm.attributesOfItem(atPath: runnerPath),
           let ownerID = (attrs[.ownerAccountID] as? NSNumber)?.uint32Value,
           ownerID != 0 {
            return .misconfigured("Privileged runner is not owned by root (UID \(ownerID)).")
        }

        let ping = runSync("/usr/bin/sudo", arguments: ["-n", runnerPath, "--ping"])
        if ping.exitCode == 0 && ping.output.contains(pingToken) {
            return .active
        }
        return .misconfigured("One-Time Access runner is present but sudoers authorization needs re-enabling.")
    }

    static func isActive() -> Bool {
        evaluateStatus().isActive
    }

    /// Builds the `/usr/bin/sudo -n` argument vector for executing the whitelisted runner.
    static func zeroPromptSudoArguments(mode: String, arguments: [String]) -> [String] {
        ["-n", runnerPath, mode] + arguments
    }

    /// Runs a whitelisted mode through Zero-Prompt `sudo -n` and returns `(exitCode, combinedOutput)`.
    static func runWhitelisted(mode: String, arguments: [String]) -> (exitCode: Int32, output: String) {
        runSync("/usr/bin/sudo", arguments: zeroPromptSudoArguments(mode: mode, arguments: arguments))
    }

    /// Installs the root-owned whitelisted runner + `visudo -cf`-validated sudoers rule using a single
    /// direct `sudo -k -S` elevation.
    static func install(adminPassword: String) async -> (success: Bool, message: String) {
        let username = NSUserName()
        guard isValidPosixUsername(username) else {
            return (false, "Current macOS username '\(username)' is not valid for sudoers configuration.")
        }

        return await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let tempDir = fm.temporaryDirectory.appendingPathComponent("YesRestoreZeroPrompt-\(UUID().uuidString)", isDirectory: true)
            let tmpRunner = tempDir.appendingPathComponent("runner.sh")
            let tmpSudoers = tempDir.appendingPathComponent("sudoers.conf")
            let installScript = tempDir.appendingPathComponent("install.sh")

            defer { try? fm.removeItem(at: tempDir) }

            do {
                try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tempDir.path)

                try runnerScriptContent().write(to: tmpRunner, atomically: true, encoding: .utf8)
                try sudoersRuleContent(forUsername: username).write(to: tmpSudoers, atomically: true, encoding: .utf8)

                let qTmpRunner = shellQuote(tmpRunner.path)
                let qTmpSudoers = shellQuote(tmpSudoers.path)
                let qRunnerDir = shellQuote(runnerDirectory)
                let qRunnerPath = shellQuote(runnerPath)
                let qSudoersPath = shellQuote(sudoersPath)

                let installerBody = """
                #!/bin/zsh -f
                set -euo pipefail
                /usr/sbin/visudo -cf \(qTmpSudoers) >/dev/null
                /bin/mkdir -p \(qRunnerDir) /etc/sudoers.d
                /bin/chmod 755 \(qRunnerDir)
                /usr/bin/install -o root -g wheel -m 0755 \(qTmpRunner) \(qRunnerPath)
                /usr/bin/install -o root -g wheel -m 0440 \(qTmpSudoers) \(qSudoersPath)
                echo "INSTALL_OK"
                """
                try installerBody.write(to: installScript, atomically: true, encoding: .utf8)
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: installScript.path)
            } catch {
                return (false, "Failed to stage One-Time Access installer: \(error.localizedDescription)")
            }

            let res = runSudoWithPassword(password: adminPassword, scriptPath: installScript.path)
            guard res.exitCode == 0 else {
                let err = res.output.trimmingCharacters(in: .whitespacesAndNewlines)
                return (false, err.isEmpty ? "Installation failed with exit code \(res.exitCode)." : err)
            }

            if isActive() {
                return (true, "One-Time Zero-Prompt Access enabled for '\(username)'. Future restores, backups, and DFU tools will run with zero password prompts.")
            }
            return (false, "Files installed, but non-interactive verification failed. Please check /etc/sudoers.d permissions.")
        }.value
    }

    /// Cleanly removes `/etc/sudoers.d/yes-restore-backup` and the privileged runner binary.
    /// If Zero-Prompt Access is already active, uninstalls immediately with zero prompts via `--self-uninstall`.
    static func revoke(adminPassword: String? = nil) async -> (success: Bool, message: String) {
        return await Task.detached(priority: .userInitiated) {
            if isActive() {
                let res = runWhitelisted(mode: "--self-uninstall", arguments: [])
                if res.exitCode == 0 && !FileManager.default.fileExists(atPath: runnerPath) {
                    return (true, "One-Time Zero-Prompt Access revoked and removed cleanly.")
                }
            }

            guard let password = adminPassword else {
                return (false, "Administrator password is required to remove damaged Zero-Prompt configuration.")
            }

            let fm = FileManager.default
            let tempDir = fm.temporaryDirectory.appendingPathComponent("YesRestoreZeroPromptRevoke-\(UUID().uuidString)", isDirectory: true)
            let uninstallScript = tempDir.appendingPathComponent("uninstall.sh")
            defer { try? fm.removeItem(at: tempDir) }

            do {
                try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tempDir.path)
                let body = """
                #!/bin/zsh -f
                set -euo pipefail
                /bin/rm -f \(shellQuote(sudoersPath))
                /bin/rm -f \(shellQuote(runnerPath))
                """
                try body.write(to: uninstallScript, atomically: true, encoding: .utf8)
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: uninstallScript.path)
            } catch {
                return (false, "Failed to prepare revoke script: \(error.localizedDescription)")
            }

            let res = runSudoWithPassword(password: password, scriptPath: uninstallScript.path)
            if res.exitCode == 0 {
                return (true, "One-Time Zero-Prompt Access revoked cleanly.")
            }
            return (false, res.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }.value
    }

    // MARK: - Private Helpers

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func runSync(_ executable: String, arguments: [String]) -> (exitCode: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            try? pipe.fileHandleForWriting.close()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            try? pipe.fileHandleForReading.close()
            process.waitUntilExit()
            return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
        } catch {
            return (1, error.localizedDescription)
        }
    }

    private static func runSudoWithPassword(password: String, scriptPath: String) -> (exitCode: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        process.arguments = ["-k", "-S", "-p", "", "--", "/bin/zsh", "-f", scriptPath]
        let inPipe = Pipe()
        let outPipe = Pipe()
        process.standardInput = inPipe
        process.standardOutput = outPipe
        process.standardError = outPipe
        do {
            try process.run()
            if let data = (password + "\n").data(using: .utf8) {
                try? inPipe.fileHandleForWriting.write(contentsOf: data)
            }
            try? inPipe.fileHandleForWriting.close()
            try? outPipe.fileHandleForWriting.close()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            try? outPipe.fileHandleForReading.close()
            process.waitUntilExit()
            return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
        } catch {
            try? inPipe.fileHandleForWriting.close()
            try? outPipe.fileHandleForWriting.close()
            return (1, error.localizedDescription)
        }
    }
}
