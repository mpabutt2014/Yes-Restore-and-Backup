//
//  AppleSiliconOOBEService.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import AppKit
import Darwin
import Foundation
import os

// MARK: - Apple Silicon OOBE & Clean User Data Models

nonisolated struct AppleSiliconLocalUserInfo: Identifiable, Hashable, Sendable {
    let username: String
    let realName: String
    let uid: Int
    let generatedUUID: String
    let homePath: String
    let isVolumeOwner: Bool
    let isCurrentUser: Bool

    var id: String { username }
}

nonisolated struct AppleSiliconUserDeleteGuardResult: Equatable, Sendable {
    let allowed: Bool
    let reason: String
}

nonisolated struct AppleSiliconOOBEPreflight: Sendable {
    let isAppleSilicon: Bool
    let chipName: String
    let modelIdentifier: String
    let osVersion: String
    let osBuild: String
    let eraseAssistantInstalled: Bool
    let eraseAssistantPath: String
    let fileVaultEnabled: Bool
    let acPowerConnected: Bool
    let batteryPercent: Int?
    let findMyActive: Bool
    let localUsers: [AppleSiliconLocalUserInfo]
    let warnings: [String]

    var volumeOwnerCount: Int {
        localUsers.filter(\.isVolumeOwner).count
    }

    var canLaunchEraseAssistant: Bool {
        isAppleSilicon && eraseAssistantInstalled
    }
}

/// Thread-safe registry tracking active `ssh`/`expect` subprocesses for immediate C-12 cancellation
/// (`SIGTERM` -> 1s -> `SIGKILL`).
nonisolated final class OOBEActiveProcessRegistry: @unchecked Sendable {
    private let processesLock = OSAllocatedUnfairLock(initialState: [UUID: Process]())

    func register(_ proc: Process) -> UUID {
        let id = UUID()
        processesLock.withLock { $0[id] = proc }
        return id
    }

    func unregister(_ id: UUID) {
        _ = processesLock.withLock { $0.removeValue(forKey: id) }
    }

    func cancelAll() {
        let active: [Process] = processesLock.withLock { table in
            let list = Array(table.values)
            table.removeAll()
            return list
        }
        for proc in active {
            Self.terminateWithGrace(proc)
        }
    }

    static func terminateWithGrace(_ proc: Process) {
        guard proc.isRunning else { return }
        proc.terminate()
        DispatchQueue.global(qos: .utility).async {
            let exitSem = DispatchSemaphore(value: 0)
            DispatchQueue.global(qos: .utility).async {
                proc.waitUntilExit()
                exitSem.signal()
            }
            if exitSem.wait(timeout: .now() + 1.0) == .timedOut && proc.isRunning {
                kill(proc.processIdentifier, SIGKILL)
                _ = exitSem.wait(timeout: .now() + 0.5)
            }
        }
    }
}

/// Safe Apple Silicon (M1–M4) Clean User Data & Factory OOBE ("Hello" Screen) Engine (v2.5.1).
///
/// HOST MACBOOK PROTECTION:
/// Never runs destructive erase or user account deletion against this running Host MacBook!
/// All wiping/cleaning actions target ONLY external target Macs:
/// - Mode 1: Remote Host -> Target M-Series Mac over Thunderbolt Bridge / LAN SSH (strictly rejects localhost/Host IPs/Host IOPlatformUUID)
/// - Mode 2: Deploy `/Volumes/<drive>/m-oobe` & clickable `M-Series OOBE Reset.command` to external bench drive for plugging into a target M-Series Mac
/// - Mode 3: Zero-Password Host-Driven Wipe via USB-C DFU (`cfgutil restore`, Tab 1)
nonisolated struct AppleSiliconOOBEService: Sendable {
    static let eraseAssistantAppPath = "/System/Library/CoreServices/Erase Assistant.app"

    private let activeProcesses = OOBEActiveProcessRegistry()

    init() {}

    /// C-12: Immediately terminates any running `ssh` / `expect` OOBE subprocess (`SIGTERM` -> 1s -> `SIGKILL`).
    nonisolated func cancelActiveOperations() {
        activeProcesses.cancelAll()
    }

    // MARK: - Pure Testable Parsers & Safety Guards

    /// Parses `diskutil apfs listUsers /` output and returns the set of uppercase UUIDs
    /// that hold `Volume Owner: Yes` on the target APFS container.
    static func parseAPFSVolumeOwnerUUIDs(from diskutilOutput: String) -> Set<String> {
        var owners: Set<String> = []
        var currentUUID: String?

        let uuidRegex = try? NSRegularExpression(
            pattern: #"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}"#
        )

        for rawLine in diskutilOutput.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("+--") || line.hasPrefix("|--") || line.contains("User ") {
                if let regex = uuidRegex,
                   let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                   let range = Range(match.range, in: line) {
                    currentUUID = String(line[range]).uppercased()
                }
            } else if line.localizedCaseInsensitiveContains("Volume Owner"),
                      let uuid = currentUUID {
                let lower = line.lowercased()
                if lower.contains("yes") || lower.contains("true") {
                    owners.insert(uuid)
                }
            }
        }
        return owners
    }

    /// Evaluates whether a local user account can be safely deleted on an Apple Silicon target without
    /// breaking Secure Enclave Volume Ownership (`LocalPolicy`) or logging out the active session.
    static func canSafelyDeleteUser(
        _ user: AppleSiliconLocalUserInfo,
        allUsers: [AppleSiliconLocalUserInfo]
    ) -> AppleSiliconUserDeleteGuardResult {
        let trimmed = user.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let reserved: Set<String> = ["root", "daemon", "nobody", "shared", "guest"]
        if trimmed.isEmpty || lower.hasPrefix("_") || reserved.contains(lower) || user.uid < 500 {
            return AppleSiliconUserDeleteGuardResult(
                allowed: false,
                reason: "Blocked: '\(trimmed)' is a protected macOS system account."
            )
        }

        if user.isCurrentUser {
            return AppleSiliconUserDeleteGuardResult(
                allowed: false,
                reason: "Blocked: '\(trimmed)' is the currently logged-in session. Use 'Erase All Content & Settings' for a full clean 'Hello' reset."
            )
        }

        let ownerCount = allUsers.filter(\.isVolumeOwner).count
        if user.isVolumeOwner && ownerCount <= 1 {
            return AppleSiliconUserDeleteGuardResult(
                allowed: false,
                reason: "Blocked (Secure Enclave Protection): '\(trimmed)' is the ONLY Apple Silicon Volume Owner. Deleting the sole Volume Owner leaves the Mac ownerless and breaks future macOS updates. Use 'Erase All Content & Settings' instead."
            )
        }

        return AppleSiliconUserDeleteGuardResult(
            allowed: true,
            reason: "Safe to remove secondary account '\(trimmed)' while preserving Apple Silicon Volume Ownership."
        )
    }

    /// Builds a safely shell-quoted `sysadminctl -deleteUser` command string.
    static func buildSysadminctlDeleteShellCommand(username: String) -> String {
        "/usr/sbin/sysadminctl -deleteUser \(shellQuote(username))"
    }

    /// H-21: Validates SSH username strictly against `^[a-zA-Z0-9._-]+$` (and rejects leading `-`).
    static func validateSSHUsername(_ username: String, allowEmpty: Bool = true) -> (allowed: Bool, reason: String?) {
        let trimmed = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return allowEmpty ? (true, nil) : (false, "SSH username is required.")
        }
        if trimmed.hasPrefix("-") {
            return (false, "Invalid SSH username: cannot begin with '-'.")
        }
        guard trimmed.range(of: #"^[a-zA-Z0-9._-]+$"#, options: .regularExpression) != nil else {
            return (false, "Invalid SSH username: only letters, digits, '.', '_', and '-' are allowed.")
        }
        return (true, nil)
    }

    /// H-21: Rejects control characters (`\r`, `\n`, `\0`) in SSH passwords to prevent `expect` command injection.
    static func validateSSHPassword(_ password: String) -> (allowed: Bool, reason: String?) {
        if password.contains("\r") || password.contains("\n") || password.contains("\0") {
            return (false, "Invalid SSH password: CR, LF, and NUL control characters are not allowed.")
        }
        return (true, nil)
    }

    /// H-21: Substring redaction of sensitive passwords before emitting to console or saving to logs.
    static func redactSensitiveText(_ text: String, secret: String) -> String {
        guard !secret.isEmpty else { return text }
        return text.replacingOccurrences(of: secret, with: "••••••••")
    }

    /// Builds sanitized SSH arguments for connecting from Host Mac to a booted target M-Series Mac
    /// over Thunderbolt Bridge or LAN.
    static func buildRemoteSSHArguments(host: String, adminUser: String, remoteCommand: String) -> [String] {
        let cleanHost = sanitizeSingleLine(host)
        let cleanUser = sanitizeSingleLine(adminUser)
        let target = cleanUser.isEmpty ? cleanHost : "\(cleanUser)@\(cleanHost)"
        return [
            "-o", "ConnectTimeout=8",
            "-o", "BatchMode=yes",
            "-o", "StrictHostKeyChecking=accept-new",
            "--",
            target,
            remoteCommand
        ]
    }

    static func buildRemoteSSHArguments(
        host: String,
        port: Int,
        adminUser: String,
        remoteCommand: String
    ) -> [String] {
        let cleanHost = sanitizeSingleLine(host)
        let cleanUser = sanitizeSingleLine(adminUser)
        let target = cleanUser.isEmpty ? cleanHost : "\(cleanUser)@\(cleanHost)"
        return [
            "-p", "\(port)",
            "-o", "ConnectTimeout=10",
            "-o", "BatchMode=yes",
            "-o", "StrictHostKeyChecking=accept-new",
            "--",
            target,
            remoteCommand
        ]
    }

    /// Parses `PANIC_ERASE_BEFORE=`, `PANIC_ERASE_DELETED=`, `PANIC_ERASE_AFTER=` lines from remote SSH output.
    static func parsePanicEraseOutput(_ lines: [String]) -> (before: Int, deleted: Int, after: Int) {
        var before = 0
        var deleted = 0
        var after = 0
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("PANIC_ERASE_BEFORE="),
               let val = Int(line.dropFirst("PANIC_ERASE_BEFORE=".count).trimmingCharacters(in: .whitespaces)) {
                before = max(0, val)
            } else if line.hasPrefix("PANIC_ERASE_DELETED="),
                      let val = Int(line.dropFirst("PANIC_ERASE_DELETED=".count).trimmingCharacters(in: .whitespaces)) {
                deleted = max(0, val)
            } else if line.hasPrefix("PANIC_ERASE_AFTER="),
                      let val = Int(line.dropFirst("PANIC_ERASE_AFTER=".count).trimmingCharacters(in: .whitespaces)) {
                after = max(0, val)
            }
        }
        return (before, deleted, after)
    }

    /// Generates the zsh script executed on the remote target Mac to count & erase kernel panic logs,
    /// `ProxiedDevice-Bridge`, `PanicReporter`, `DumpPanic` breadcrumb, NVRAM panic-info, and optional unified logs.
    static func buildRemotePanicEraseScript(
        hostUUID: String,
        clearUnifiedLogs: Bool,
        dryRun: Bool
    ) -> String {
        let cleanUUID = sanitizeSingleLine(hostUUID)
        let clearFlag = clearUnifiedLogs ? "1" : "0"
        let dryFlag = dryRun ? "1" : "0"
        return """
        #!/bin/zsh -f
        set -u
        export PATH="/usr/sbin:/usr/bin:/sbin:/bin"
        echo ""

        HOST_UUID=\(shellQuote(cleanUUID))
        CLEAR_UNIFIED="\(clearFlag)"
        DRY_RUN="\(dryFlag)"

        REMOTE_UUID="$(/usr/sbin/ioreg -rd1 -c IOPlatformExpertDevice 2>/dev/null | /usr/bin/awk -F'"' '/IOPlatformUUID/{print $4; exit}')"
        if [[ -n "$HOST_UUID" && "$REMOTE_UUID" == "$HOST_UUID" ]]; then
            echo "[ERROR] Blocked by Host MacBook Protection: SSH target resolved to this Host MacBook (matching IOPlatformUUID)."
            exit 99
        fi

        count_panic_artifacts() {
            local cnt=0 d c
            for d in \\
                /Library/Logs/DiagnosticReports \\
                /Library/Logs/DiagnosticReports/Retired \\
                /Library/Logs/DiagnosticReports/ProxiedDevice-Bridge \\
                /Library/Logs/DiagnosticReports/ProxiedDevice-Bridge/Retired; do
                if [[ -d "$d" && ! -L "$d" ]]; then
                    c="$(/usr/bin/find -P "$d" -maxdepth 1 -type f \\( -iname "*panic*" -o -iname "Kernel*.panic" -o -iname "ResetCounter*.ips" -o -iname "bridge-*.ips" \\) 2>/dev/null | /usr/bin/wc -l | /usr/bin/tr -d ' ')"
                    cnt=$(( cnt + ${c:-0} ))
                fi
            done
            for d in /Library/Logs/PanicReporter /private/var/db/PanicReporter; do
                if [[ -d "$d" && ! -L "$d" ]]; then
                    c="$(/usr/bin/find -P "$d" -mindepth 1 -maxdepth 2 -type f 2>/dev/null | /usr/bin/wc -l | /usr/bin/tr -d ' ')"
                    cnt=$(( cnt + ${c:-0} ))
                fi
            done
            if [[ -f /private/var/db/com.apple.DumpPanic.panicLogPathBreadcrumb && ! -L /private/var/db/com.apple.DumpPanic.panicLogPathBreadcrumb ]]; then
                cnt=$(( cnt + 1 ))
            fi
            echo "$cnt"
        }

        BEFORE_COUNT="$(count_panic_artifacts)"
        DELETED_COUNT=0
        echo "[INFO] Target panic artifacts detected before erase: $BEFORE_COUNT"

        for d in \\
            /Library/Logs/DiagnosticReports \\
            /Library/Logs/DiagnosticReports/Retired \\
            /Library/Logs/DiagnosticReports/ProxiedDevice-Bridge \\
            /Library/Logs/DiagnosticReports/ProxiedDevice-Bridge/Retired; do
            if [[ -d "$d" && ! -L "$d" ]]; then
                while IFS= read -r f; do
                    [[ -z "$f" ]] && continue
                    if [[ "$DRY_RUN" == "1" ]]; then
                        echo "[DRY-RUN] Would delete panic artifact: $f"
                        DELETED_COUNT=$(( DELETED_COUNT + 1 ))
                    else
                        if /bin/rm -f -- "$f" 2>/dev/null; then
                            echo "[OK] Deleted: $f"
                            DELETED_COUNT=$(( DELETED_COUNT + 1 ))
                        else
                            echo "[WARN] Could not delete: $f"
                        fi
                    fi
                done < <(/usr/bin/find -P "$d" -maxdepth 1 -type f \\( -iname "*panic*" -o -iname "Kernel*.panic" -o -iname "ResetCounter*.ips" -o -iname "bridge-*.ips" \\) 2>/dev/null | /usr/bin/sort)
            fi
        done

        for d in /Library/Logs/PanicReporter /private/var/db/PanicReporter; do
            if [[ -d "$d" && ! -L "$d" ]]; then
                while IFS= read -r f; do
                    [[ -z "$f" ]] && continue
                    if [[ "$DRY_RUN" == "1" ]]; then
                        echo "[DRY-RUN] Would delete PanicReporter staging file: $f"
                        DELETED_COUNT=$(( DELETED_COUNT + 1 ))
                    else
                        if /bin/rm -f -- "$f" 2>/dev/null; then
                            echo "[OK] Deleted: $f"
                            DELETED_COUNT=$(( DELETED_COUNT + 1 ))
                        else
                            echo "[WARN] Could not delete: $f"
                        fi
                    fi
                done < <(/usr/bin/find -P "$d" -mindepth 1 -maxdepth 2 -type f 2>/dev/null | /usr/bin/sort)
            fi
        done

        BREADCRUMB="/private/var/db/com.apple.DumpPanic.panicLogPathBreadcrumb"
        if [[ -f "$BREADCRUMB" && ! -L "$BREADCRUMB" ]]; then
            if [[ "$DRY_RUN" == "1" ]]; then
                echo "[DRY-RUN] Would delete DumpPanic breadcrumb: $BREADCRUMB"
                DELETED_COUNT=$(( DELETED_COUNT + 1 ))
            else
                if /bin/rm -f -- "$BREADCRUMB" 2>/dev/null; then
                    echo "[OK] Deleted: $BREADCRUMB"
                    DELETED_COUNT=$(( DELETED_COUNT + 1 ))
                else
                    echo "[WARN] Could not delete: $BREADCRUMB"
                fi
            fi
        fi

        if [[ "$DRY_RUN" == "1" ]]; then
            echo "[DRY-RUN] Would clear NVRAM key aapl,panic-info (best-effort)"
        else
            /usr/sbin/nvram -d aapl,panic-info >/dev/null 2>&1 || true
            echo "[INFO] Best-effort NVRAM panic-info clear complete."
        fi

        if [[ "$CLEAR_UNIFIED" == "1" ]]; then
            if [[ "$DRY_RUN" == "1" ]]; then
                echo "[DRY-RUN] Would run: /usr/bin/log erase --all"
            else
                if /usr/bin/log erase --all >/dev/null 2>&1; then
                    echo "[OK] Cleared macOS unified logs (log erase --all)."
                else
                    echo "[WARN] Unified log erase returned non-zero (best-effort)."
                fi
            fi
        fi

        if [[ "$DRY_RUN" == "1" ]]; then
            AFTER_COUNT="$BEFORE_COUNT"
        else
            AFTER_COUNT="$(count_panic_artifacts)"
        fi

        echo "PANIC_ERASE_BEFORE=$BEFORE_COUNT"
        echo "PANIC_ERASE_DELETED=$DELETED_COUNT"
        echo "PANIC_ERASE_AFTER=$AFTER_COUNT"
        """
    }

    /// Validates that an SSH host string does NOT point to this running Host MacBook
    /// and cannot be interpreted as an SSH option flag or shell/AppleScript injection.
    static func validateRemoteTargetHost(_ host: String) -> (allowed: Bool, reason: String?) {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanHost.isEmpty else {
            return (false, "Enter the target M-Series Mac's hostname or IP address (e.g., Target-MacBook.local or Thunderbolt Bridge IP).")
        }
        if cleanHost.hasPrefix("-") {
            return (false, "Invalid hostname: target host cannot begin with '-'.")
        }
        if cleanHost.rangeOfCharacter(from: .newlines) != nil || cleanHost.rangeOfCharacter(from: .whitespaces) != nil {
            return (false, "Invalid hostname: target host cannot contain spaces or line breaks.")
        }
        if HostMachineProtection.isHostSelfTargetAddress(cleanHost) {
            return (
                false,
                "Blocked by Host MacBook Protection: '\(cleanHost)' resolves to this Host MacBook. Only external/remote target Macs may be inspected or erased."
            )
        }
        return (true, nil)
    }

    private static func sanitizeSingleLine(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    /// M-19: Pure helper building the interactive Terminal `ssh` command with `--` before target
    /// AND remote `IOPlatformUUID` Host MacBook Protection verification before launching Erase Assistant.
    static func buildInteractiveSSHTerminalCommand(
        host: String,
        adminUser: String,
        launchEraseAssistant: Bool,
        hostUUID: String = HostMachineProtection.hostPlatformUUID
    ) -> String? {
        guard validateRemoteTargetHost(host).allowed,
              validateSSHUsername(adminUser, allowEmpty: true).allowed else {
            return nil
        }
        let cleanHost = sanitizeSingleLine(host)
        let cleanUser = sanitizeSingleLine(adminUser)
        let target = cleanUser.isEmpty ? cleanHost : "\(cleanUser)@\(cleanHost)"
        if launchEraseAssistant {
            let cleanHostUUID = sanitizeSingleLine(hostUUID)
            let uuidGuard: String
            if !cleanHostUUID.isEmpty {
                uuidGuard = "REMOTE_UUID=\"$(/usr/sbin/ioreg -rd1 -c IOPlatformExpertDevice 2>/dev/null | /usr/bin/grep IOPlatformUUID | /usr/bin/cut -d \"\\\"\" -f 4 | /usr/bin/head -n 1)\"; if [ \"$REMOTE_UUID\" = \"\(cleanHostUUID)\" ]; then echo \"[ERROR] Blocked by Host MacBook Protection: SSH target resolved to this Host MacBook (matching IOPlatformUUID).\"; exit 99; fi; "
            } else {
                uuidGuard = ""
            }
            let remoteScript = "\(uuidGuard)open \"/System/Library/CoreServices/Erase Assistant.app\" && echo \"Erase Assistant opened on target screen!\""
            return "ssh -t -- \(shellQuote(target)) \(shellQuote(remoteScript))"
        } else {
            return "ssh -- \(shellQuote(target))"
        }
    }

    // MARK: - Local Host Safety Guard (Host Erase & Local User Deletion Permanently Blocked)

    nonisolated func runLocalPreflight(
        onLine: @escaping @Sendable (String) -> Void
    ) async -> AppleSiliconOOBEPreflight {
        await Task.detached(priority: .userInitiated) {
            let chip = Self.runRead("/usr/sbin/sysctl", ["-n", "machdep.cpu.brand_string"])
            let model = Self.runRead("/usr/sbin/sysctl", ["-n", "hw.model"])
            let osVer = Self.runRead("/usr/bin/sw_vers", ["-productVersion"])
            let osBuild = Self.runRead("/usr/bin/sw_vers", ["-buildVersion"])
            let isArm = Self.runRead("/usr/bin/uname", ["-m"]) == "arm64"
            onLine("[INFO] Host MacBook Protection is ACTIVE — local Host Mac (\(model)) is permanently protected and excluded from all erase/user-clearing modes.")
            onLine("[INFO] Use Remote Target Mac (SSH over Thunderbolt Bridge / LAN), USB-C DFU Restore (Tab 1), or Deploy /m-oobe to an External Bench Drive.")
            return AppleSiliconOOBEPreflight(
                isAppleSilicon: isArm,
                chipName: chip.isEmpty ? (isArm ? "Apple Silicon" : "Intel") : chip,
                modelIdentifier: model,
                osVersion: osVer,
                osBuild: osBuild,
                eraseAssistantInstalled: false,
                eraseAssistantPath: Self.eraseAssistantAppPath,
                fileVaultEnabled: false,
                acPowerConnected: true,
                batteryPercent: nil,
                findMyActive: false,
                localUsers: [],
                warnings: [
                    "Host MacBook Protection is active: this Host Mac cannot be erased or have its user accounts cleared from Yes Restore & Backup."
                ]
            )
        }.value
    }

    nonisolated func launchLocalEraseAssistant(
        onLine: @escaping @Sendable (String) -> Void
    ) async -> (success: Bool, message: String) {
        let msg = "Blocked by Host MacBook Protection: Local Erase Assistant cannot be launched on this Host MacBook. Target a remote Mac over SSH, use USB-C DFU Restore, or deploy m-oobe to an external drive."
        onLine("[ERROR] \(msg)")
        return (false, msg)
    }

    nonisolated func deleteExtraLocalUser(
        user: AppleSiliconLocalUserInfo,
        allUsers: [AppleSiliconLocalUserInfo],
        onLine: @escaping @Sendable (String) -> Void
    ) async -> (success: Bool, message: String) {
        let msg = "Blocked by Host MacBook Protection: Local Host MacBook user accounts cannot be deleted from Yes Restore & Backup."
        onLine("[ERROR] \(msg)")
        return (false, msg)
    }

    // MARK: - Mode 1: Deploy /Volumes/<drive>/m-oobe + Clickable Bench Helper (For External Target Macs)

    nonisolated func deployMOOBEHelpers(
        toDrive drivePath: String,
        onLine: @escaping @Sendable (String) -> Void
    ) async -> (success: Bool, message: String) {
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let driveURL = URL(fileURLWithPath: drivePath)
            guard fm.fileExists(atPath: driveURL.path) else {
                let msg = "Active drive path not found: \(drivePath)"
                onLine("[ERROR] \(msg)")
                return (false, msg)
            }

            let cliURL = driveURL.appendingPathComponent("m-oobe")
            let cmdURL = driveURL.appendingPathComponent("M-Series OOBE Reset.command")

            do {
                try Self.generateMOOBEScript().write(to: cliURL, atomically: true, encoding: .utf8)
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cliURL.path)

                try Self.generateMOOBECommandLauncher().write(to: cmdURL, atomically: true, encoding: .utf8)
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cmdURL.path)

                onLine("[OK] Deployed executable CLI: \(cliURL.path)")
                onLine("[OK] Deployed clickable launcher: \(cmdURL.path)")
                let msg = "Deployed M-Series OOBE bench helpers to \(drivePath). Plug this external drive into any target M-Series Mac and double-click 'M-Series OOBE Reset.command'."
                onLine("[DONE] \(msg)")
                return (true, msg)
            } catch {
                let msg = "Failed to deploy M-Series OOBE helpers: \(error.localizedDescription)"
                onLine("[ERROR] \(msg)")
                return (false, msg)
            }
        }.value
    }

    static func generateMOOBEScript() -> String {
        """
        #!/bin/bash
        # Yes Restore & Backup — Apple Silicon (M-Series) Clean User Data & Factory OOBE Helper
        # Developed by Muhammad Muzammal Ashraf
        set -euo pipefail

        echo "======================================================================"
        echo "  Yes Restore & Backup — Apple Silicon (M-Series) OOBE Reset Helper"
        echo "  Developed by Muhammad Muzammal Ashraf"
        echo "======================================================================"

        ARCH="$(uname -m)"
        MODEL="$(sysctl -n hw.model 2>/dev/null || echo Unknown)"
        CHIP="$(sysctl -n machdep.cpu.brand_string 2>/dev/null || echo Unknown)"
        OS_VER="$(sw_vers -productVersion 2>/dev/null || echo Unknown)"
        OS_BUILD="$(sw_vers -buildVersion 2>/dev/null || echo Unknown)"

        echo "[INFO] Architecture : $ARCH"
        echo "[INFO] Model / Chip : $MODEL ($CHIP)"
        echo "[INFO] macOS Build  : macOS $OS_VER ($OS_BUILD)"

        if [ "$ARCH" != "arm64" ]; then
            echo "[ERROR] This helper is for Apple Silicon (M1-M4) Macs. Detected: $ARCH."
            exit 1
        fi

        if nvram -p 2>/dev/null | grep -q "fmm-mobileme-token-FMM"; then
            echo "[WARN] Find My Mac / Activation Lock token detected. Ensure iCloud password is ready."
        else
            echo "[INFO] Find My Mac  : Not active in NVRAM."
        fi

        echo "[INFO] APFS Volume Owners:"
        diskutil apfs listUsers / 2>/dev/null | grep -E "User |Volume Owner|Type:" || true

        echo "[INFO] Scrubbing kernel panic logs & PanicReporter staging files (best-effort)..."
        for d in /Library/Logs/DiagnosticReports /Library/Logs/DiagnosticReports/Retired /Library/Logs/DiagnosticReports/ProxiedDevice-Bridge /Library/Logs/DiagnosticReports/ProxiedDevice-Bridge/Retired; do
            if [ -d "$d" ] && [ ! -L "$d" ]; then
                /usr/bin/find -P "$d" -maxdepth 1 -type f \\( -iname "*panic*" -o -iname "Kernel*.panic" -o -iname "ResetCounter*.ips" -o -iname "bridge-*.ips" \\) -delete 2>/dev/null || true
            fi
        done
        for d in /Library/Logs/PanicReporter /private/var/db/PanicReporter; do
            if [ -d "$d" ] && [ ! -L "$d" ]; then
                /usr/bin/find -P "$d" -mindepth 1 -maxdepth 2 -type f -delete 2>/dev/null || true
            fi
        done
        if [ -f /private/var/db/com.apple.DumpPanic.panicLogPathBreadcrumb ] && [ ! -L /private/var/db/com.apple.DumpPanic.panicLogPathBreadcrumb ]; then
            /bin/rm -f -- /private/var/db/com.apple.DumpPanic.panicLogPathBreadcrumb 2>/dev/null || true
        fi
        /usr/sbin/nvram -d aapl,panic-info >/dev/null 2>&1 || true

        ERASE_APP="/System/Library/CoreServices/Erase Assistant.app"
        if [ ! -d "$ERASE_APP" ]; then
            echo "[ERROR] Erase Assistant.app not found (requires macOS 12 Monterey or newer)."
            exit 1
        fi

        echo "[DONE] Launching Apple Erase All Content & Settings -> Factory 'Hello' Screen (~2 min)..."
        open "$ERASE_APP" || open -b com.apple.Erase-Assistant
        """
    }

    static func generateMOOBECommandLauncher() -> String {
        """
        #!/bin/bash
        # Double-click on any booted target Apple Silicon (M1-M4) Mac to run pre-flight & launch Factory 'Hello' Reset
        DIR="$(cd "$(dirname "$0")" && pwd)"
        "$DIR/m-oobe"
        """
    }

    // MARK: - Mode 2: Remote Host -> Target OOBE over Thunderbolt Bridge / LAN SSH (Host-Protected!)

    nonisolated func runRemoteSSHInspect(
        host: String,
        adminUser: String,
        onLine: @escaping @Sendable (String) -> Void
    ) async -> (success: Bool, message: String) {
        let check = Self.validateRemoteTargetHost(host)
        guard check.allowed else {
            let msg = check.reason ?? "Invalid target host."
            onLine("[ERROR] \(msg)")
            return (false, msg)
        }
        let userCheck = Self.validateSSHUsername(adminUser, allowEmpty: true)
        guard userCheck.allowed else {
            let msg = userCheck.reason ?? "Invalid SSH username."
            onLine("[ERROR] \(msg)")
            return (false, msg)
        }
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let hostUUID = HostMachineProtection.hostPlatformUUID

        let remoteCmd = """
        REMOTE_UUID="$(ioreg -rd1 -c IOPlatformExpertDevice 2>/dev/null | awk -F'"' '/IOPlatformUUID/{print $4; exit}')"; \
        if [ -n "\(hostUUID)" ] && [ "$REMOTE_UUID" = "\(hostUUID)" ]; then echo "[ERROR] Blocked by Host MacBook Protection: SSH target resolved to this Host MacBook (matching IOPlatformUUID)."; exit 99; fi; \
        echo "[INFO] Hostname : $(scutil --get ComputerName 2>/dev/null || hostname)"; \
        echo "[INFO] Arch/Chip: $(uname -m) — $(sysctl -n machdep.cpu.brand_string 2>/dev/null)"; \
        echo "[INFO] Model    : $(sysctl -n hw.model 2>/dev/null)"; \
        echo "[INFO] macOS    : $(sw_vers -productVersion) ($(sw_vers -buildVersion))"; \
        echo "[INFO] FileVault: $(fdesetup status 2>/dev/null)"; \
        echo "[INFO] Find My  : $(nvram -p 2>/dev/null | grep -q fmm-mobileme-token-FMM && echo ACTIVE || echo Inactive)"; \
        echo "[INFO] Local Users (UID >= 500):"; \
        dscl . -list /Users UniqueID | awk '$2 >= 500 && $1 !~ /^_/ {print "  - " $1 " (UID " $2 ")"}'; \
        echo "[INFO] APFS Volume Owners:"; \
        diskutil apfs listUsers / 2>/dev/null | grep -E "User |Volume Owner|Type:" || true; \
        PANIC_COUNT=0; \
        for d in /Library/Logs/DiagnosticReports /Library/Logs/DiagnosticReports/Retired /Library/Logs/DiagnosticReports/ProxiedDevice-Bridge /Library/Logs/DiagnosticReports/ProxiedDevice-Bridge/Retired; do \
          if [ -d "$d" ] && [ ! -L "$d" ]; then \
            c=$(/usr/bin/find -P "$d" -maxdepth 1 -type f \\( -iname "*panic*" -o -iname "Kernel*.panic" -o -iname "ResetCounter*.ips" -o -iname "bridge-*.ips" \\) 2>/dev/null | /usr/bin/wc -l | /usr/bin/tr -d ' '); \
            PANIC_COUNT=$((PANIC_COUNT + ${c:-0})); \
          fi; \
        done; \
        for d in /Library/Logs/PanicReporter /private/var/db/PanicReporter; do \
          if [ -d "$d" ] && [ ! -L "$d" ]; then \
            c=$(/usr/bin/find -P "$d" -mindepth 1 -maxdepth 2 -type f 2>/dev/null | /usr/bin/wc -l | /usr/bin/tr -d ' '); \
            PANIC_COUNT=$((PANIC_COUNT + ${c:-0})); \
          fi; \
        done; \
        if [ -f /private/var/db/com.apple.DumpPanic.panicLogPathBreadcrumb ] && [ ! -L /private/var/db/com.apple.DumpPanic.panicLogPathBreadcrumb ]; then \
          PANIC_COUNT=$((PANIC_COUNT + 1)); \
        fi; \
        echo "PANIC_LOGS: $PANIC_COUNT"
        """

        return await runRemoteSSHCommand(
            title: "Remote M-Series Inspection (\(cleanHost))",
            host: cleanHost,
            adminUser: adminUser,
            remoteCommand: remoteCmd,
            onLine: onLine
        )
    }

    nonisolated func runRemoteSSHLaunchEraseAssistant(
        host: String,
        adminUser: String,
        onLine: @escaping @Sendable (String) -> Void
    ) async -> (success: Bool, message: String) {
        let check = Self.validateRemoteTargetHost(host)
        guard check.allowed else {
            let msg = check.reason ?? "Invalid target host."
            onLine("[ERROR] \(msg)")
            return (false, msg)
        }
        let userCheck = Self.validateSSHUsername(adminUser, allowEmpty: true)
        guard userCheck.allowed else {
            let msg = userCheck.reason ?? "Invalid SSH username."
            onLine("[ERROR] \(msg)")
            return (false, msg)
        }
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let hostUUID = HostMachineProtection.hostPlatformUUID

        let remoteCmd = """
        REMOTE_UUID="$(ioreg -rd1 -c IOPlatformExpertDevice 2>/dev/null | awk -F'"' '/IOPlatformUUID/{print $4; exit}')"; \
        if [ -n "\(hostUUID)" ] && [ "$REMOTE_UUID" = "\(hostUUID)" ]; then echo "[ERROR] Blocked by Host MacBook Protection: SSH target resolved to this Host MacBook (matching IOPlatformUUID). Refusing to launch Erase Assistant."; exit 99; fi; \
        if [ "$(uname -m)" != "arm64" ]; then echo "[ERROR] Target is not Apple Silicon ($(uname -m))."; exit 1; fi; \
        SCRUB_CMD='for d in /Library/Logs/DiagnosticReports /Library/Logs/DiagnosticReports/Retired /Library/Logs/DiagnosticReports/ProxiedDevice-Bridge /Library/Logs/DiagnosticReports/ProxiedDevice-Bridge/Retired; do [ -d "$d" ] && [ ! -L "$d" ] && /usr/bin/find -P "$d" -maxdepth 1 -type f \\( -iname "*panic*" -o -iname "Kernel*.panic" -o -iname "ResetCounter*.ips" -o -iname "bridge-*.ips" \\) -delete 2>/dev/null || true; done; for d in /Library/Logs/PanicReporter /private/var/db/PanicReporter; do [ -d "$d" ] && [ ! -L "$d" ] && /usr/bin/find -P "$d" -mindepth 1 -maxdepth 2 -type f -delete 2>/dev/null || true; done; [ -f /private/var/db/com.apple.DumpPanic.panicLogPathBreadcrumb ] && [ ! -L /private/var/db/com.apple.DumpPanic.panicLogPathBreadcrumb ] && /bin/rm -f -- /private/var/db/com.apple.DumpPanic.panicLogPathBreadcrumb 2>/dev/null || true; /usr/sbin/nvram -d aapl,panic-info >/dev/null 2>&1 || true'; \
        if [ "$(/usr/bin/id -u)" -eq 0 ]; then /bin/sh -c "$SCRUB_CMD" || true; else /usr/bin/sudo -n /bin/sh -c "$SCRUB_CMD" 2>/dev/null || /bin/sh -c "$SCRUB_CMD" || true; fi; \
        echo "[INFO] Best-effort kernel panic log scrub completed before Erase Assistant launch."; \
        open "/System/Library/CoreServices/Erase Assistant.app" || open -b com.apple.Erase-Assistant; \
        echo "[DONE] Erase Assistant opened on target M-Series Mac display — click Continue & authenticate on the target screen to finish clean 'Hello' wipe (~2 min)."
        """

        return await runRemoteSSHCommand(
            title: "Remote Launch Erase Assistant (\(cleanHost))",
            host: cleanHost,
            adminUser: adminUser,
            remoteCommand: remoteCmd,
            onLine: onLine
        )
    }

    /// Connects to a remote booted Mac over SSH (Thunderbolt Bridge or LAN) with Host MacBook Protection,
    /// counts panic artifacts before, erases panic logs (`DiagnosticReports`, `Retired`, `ProxiedDevice-Bridge`,
    /// `PanicReporter`, `DumpPanic` breadcrumb, best-effort `nvram -d aapl,panic-info`, and optional `log erase --all`),
    /// counts after, and returns parsed counts.
    nonisolated func erasePanicLogsOverSSH(
        host: String,
        port: Int = 22,
        username: String,
        password: String,
        clearUnifiedLogs: Bool = false,
        dryRun: Bool = false,
        onLine: @escaping @Sendable (String) -> Void
    ) async -> (exitCode: Int32, summary: String, erasedCount: Int, remainingCount: Int) {
        let check = Self.validateRemoteTargetHost(host)
        guard check.allowed else {
            let msg = check.reason ?? "Invalid target host."
            onLine("[ERROR] \(msg)")
            return (1, msg, 0, 0)
        }
        guard (1...65535).contains(port) else {
            let msg = "Invalid SSH port: \(port). Port must be between 1 and 65535."
            onLine("[ERROR] \(msg)")
            return (1, msg, 0, 0)
        }

        // H-21: Strict username & password validation
        let userCheck = Self.validateSSHUsername(username, allowEmpty: true)
        guard userCheck.allowed else {
            let msg = userCheck.reason ?? "Invalid SSH username."
            onLine("[ERROR] \(msg)")
            return (1, msg, 0, 0)
        }
        let pwCheck = Self.validateSSHPassword(password)
        guard pwCheck.allowed else {
            let msg = pwCheck.reason ?? "Invalid SSH password."
            onLine("[ERROR] \(msg)")
            return (1, msg, 0, 0)
        }

        let cleanHost = Self.sanitizeSingleLine(host)
        let cleanUser = Self.sanitizeSingleLine(username)

        let hostUUID = HostMachineProtection.hostPlatformUUID
        let payloadScript = Self.buildRemotePanicEraseScript(
            hostUUID: hostUUID,
            clearUnifiedLogs: clearUnifiedLogs,
            dryRun: dryRun
        )
        let payloadB64 = Data(payloadScript.utf8).base64EncodedString()
        let target = cleanUser.isEmpty ? cleanHost : "\(cleanUser)@\(cleanHost)"
        let registry = self.activeProcesses

        return await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) {
                onLine("======================================================================")
                onLine("  Remote Panic Log Eraser over SSH (\(cleanHost):\(port))\(dryRun ? " [DRY-RUN]" : "")")
                onLine("======================================================================")
                onLine("[INFO] Connecting via SSH to \(target) (port \(port))...")

                let res: (exitCode: Int32, stdout: String, stderr: String)

                if password.isEmpty {
                    let remoteCmd = """
                    if [ "$(/usr/bin/id -u)" -eq 0 ]; then printf '%s' '\(payloadB64)' | /usr/bin/base64 -D | /bin/zsh -f; else printf '%s' '\(payloadB64)' | /usr/bin/base64 -D | /usr/bin/sudo -n /bin/zsh -f; fi
                    """
                    let args = Self.buildRemoteSSHArguments(
                        host: cleanHost,
                        port: port,
                        adminUser: cleanUser,
                        remoteCommand: remoteCmd
                    )
                    res = Self.runCommand("/usr/bin/ssh", args, timeout: 45, registry: registry)
                } else {
                    let remoteCmd = """
                    if [ "$(/usr/bin/id -u)" -eq 0 ]; then printf '%s' '\(payloadB64)' | /usr/bin/base64 -D | /bin/zsh -f; else /usr/bin/sudo -k -p 'YES_SUDO_PROMPT:' /bin/sh -c "printf '%s' '\(payloadB64)' | /usr/bin/base64 -D | /bin/zsh -f"; fi
                    """
                    let fm = FileManager.default
                    let tempDir = fm.temporaryDirectory.appendingPathComponent("YesRestoreSSHExpect-\(UUID().uuidString)", isDirectory: true)
                    let expectFile = tempDir.appendingPathComponent("ssh_panic_erase.exp")
                    defer { try? fm.removeItem(at: tempDir) }

                    // H-21: Explicit `timeout` branch in expect script exits cleanly with 124
                    let expectScript = #"""
                    set timeout 45
                    log_user 1
                    set ssh_pass $env(YES_SSH_PASS)
                    set ssh_pw_sent 0
                    set sudo_pw_sent 0

                    spawn -noecho /usr/bin/ssh -tt -p $env(YES_SSH_PORT) -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new -o NumberOfPasswordPrompts=1 -- $env(YES_SSH_TARGET) $env(YES_SSH_CMD)

                    expect {
                        -re {(?i)are you sure you want to continue connecting} {
                            send -- "yes\r"
                            exp_continue
                        }
                        -re {YES_SUDO_PROMPT:} {
                            if {$sudo_pw_sent >= 1} {
                                send_user "\n\[ERROR\] Remote sudo password rejected.\n"
                                catch {close}
                                catch {wait}
                                exit 2
                            }
                            incr sudo_pw_sent
                            send -- "$ssh_pass\r"
                            exp_continue
                        }
                        -re {(?i)(password|passphrase).*?:} {
                            if {$ssh_pw_sent >= 1} {
                                send_user "\n\[ERROR\] Remote SSH password rejected.\n"
                                catch {close}
                                catch {wait}
                                exit 2
                            }
                            incr ssh_pw_sent
                            send -- "$ssh_pass\r"
                            exp_continue
                        }
                        timeout {
                            send_user "\n[ERROR] SSH session timed out\n"
                            catch {close}
                            catch {wait}
                            exit 124
                        }
                        eof
                    }

                    lassign [wait] pid spawnid os_error_flag value
                    if {$os_error_flag == 0} {
                        exit $value
                    }
                    exit 1
                    """#

                    do {
                        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
                        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tempDir.path)
                        try expectScript.write(to: expectFile, atomically: true, encoding: .utf8)
                        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: expectFile.path)
                    } catch {
                        let msg = "Failed preparing secure SSH session script: \(error.localizedDescription)"
                        onLine("[ERROR] \(msg)")
                        return (1, msg, 0, 0)
                    }

                    var env = ProcessInfo.processInfo.environment
                    env["YES_SSH_PASS"] = password
                    env["YES_SSH_PORT"] = "\(port)"
                    env["YES_SSH_TARGET"] = target
                    env["YES_SSH_CMD"] = remoteCmd

                    res = Self.runCommand("/usr/bin/expect", ["-f", expectFile.path], timeout: 55, environment: env, registry: registry)
                }

                // H-21: Always redact any substring occurrence of `password` BEFORE emitting to console OR collecting for logs!
                var collectedLines: [String] = []
                for raw in res.stdout.components(separatedBy: .newlines) {
                    var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if t.contains("YES_SUDO_PROMPT:") {
                        t = t.replacingOccurrences(of: "YES_SUDO_PROMPT:", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    if !password.isEmpty && t == password {
                        continue
                    }
                    t = Self.redactSensitiveText(t, secret: password)
                    guard !t.isEmpty else { continue }
                    if t.lowercased().hasPrefix("connection to ") && t.lowercased().hasSuffix(" closed.") {
                        continue
                    }
                    collectedLines.append(t)
                    onLine(t)
                }
                for raw in res.stderr.components(separatedBy: .newlines) {
                    var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !password.isEmpty && t == password {
                        continue
                    }
                    t = Self.redactSensitiveText(t, secret: password)
                    guard !t.isEmpty else { continue }
                    collectedLines.append(t)
                    onLine("[WARN] \(t)")
                }

                if res.exitCode == 99 {
                    let msg = "Blocked by Host MacBook Protection: remote target matched this Host MacBook's hardware UUID."
                    onLine("[ERROR] \(msg)")
                    return (99, msg, 0, 0)
                }

                let parsed = Self.parsePanicEraseOutput(collectedLines)
                if res.exitCode == 0 {
                    let summary: String
                    if dryRun {
                        summary = "Dry-run complete on \(cleanHost): found \(parsed.before) panic artifact(s) that would be erased (no files modified)."
                    } else if parsed.before == 0 && parsed.after == 0 {
                        summary = "Target \(cleanHost) is already clean (0 panic artifacts found)."
                    } else {
                        summary = "Erased \(parsed.deleted) of \(parsed.before) panic artifact(s) on \(cleanHost) (\(parsed.after) remaining)."
                    }
                    onLine("[DONE] \(summary)")
                    return (0, summary, parsed.deleted, parsed.after)
                }

                let combinedLower = Self.redactSensitiveText(res.stdout + "\n" + res.stderr, secret: password).lowercased()
                let hint: String
                if combinedLower.contains("a password is required") || combinedLower.contains("remote sudo password rejected") {
                    hint = "Remote sudo authentication required or password rejected on \(cleanHost). Verify the target Mac's administrator password."
                } else if combinedLower.contains("permission denied") || combinedLower.contains("publickey") || combinedLower.contains("remote ssh password rejected") {
                    hint = "SSH authentication failed on \(cleanHost). Verify the username, password, and Remote Login permissions on the target Mac."
                } else if res.exitCode == -15 || res.exitCode == 124 {
                    hint = "SSH panic log erase timed out or was cancelled connecting to \(cleanHost):\(port). Verify Thunderbolt Bridge / LAN connectivity."
                } else {
                    hint = "Remote panic log erase failed on \(cleanHost) (exit \(res.exitCode)). Verify target Mac has Remote Login ON and admin credentials are valid."
                }
                onLine("[ERROR] \(hint)")
                return (res.exitCode, hint, parsed.deleted, parsed.after)
            }.value
        } onCancel: {
            registry.cancelAll()
        }
    }

    nonisolated private func runRemoteSSHCommand(
        title: String,
        host: String,
        adminUser: String,
        remoteCommand: String,
        onLine: @escaping @Sendable (String) -> Void
    ) async -> (success: Bool, message: String) {
        let registry = self.activeProcesses
        return await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) {
                onLine("======================================================================")
                onLine("  \(title)")
                onLine("======================================================================")
                let args = Self.buildRemoteSSHArguments(host: host, adminUser: adminUser, remoteCommand: remoteCommand)
                onLine("[INFO] Connecting via SSH to \(adminUser.isEmpty ? host : "\(adminUser)@\(host)")...")
                let res = Self.runCommand("/usr/bin/ssh", args, timeout: 15, registry: registry)

                for line in res.stdout.components(separatedBy: .newlines) {
                    let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty { onLine(t) }
                }
                for line in res.stderr.components(separatedBy: .newlines) {
                    let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty { onLine("[WARN] \(t)") }
                }

                if res.exitCode == 99 {
                    let msg = "Blocked by Host MacBook Protection: remote target matched this Host MacBook's hardware UUID."
                    onLine("[ERROR] \(msg)")
                    return (false, msg)
                }

                if res.exitCode == 0 {
                    let msg = "\(title) completed."
                    onLine("[DONE] \(msg)")
                    return (true, msg)
                }

                let hint = res.stderr.localizedCaseInsensitiveContains("permission denied") || res.stderr.localizedCaseInsensitiveContains("publickey")
                    ? "SSH key auth not configured on target Mac. Enable Remote Login on target and click 'Open Interactive SSH Terminal' to authenticate with password."
                    : "SSH failed (exit \(res.exitCode)). Verify target Mac is on Thunderbolt Bridge / same LAN and System Settings -> General -> Sharing -> Remote Login is ON."
                onLine("[ERROR] \(hint)")
                return (false, hint)
            }.value
        } onCancel: {
            registry.cancelAll()
        }
    }

    /// M-19: Opens macOS Terminal with an interactive SSH session when password login is required on a target M-Series Mac.
    /// Rejects any address targeting this Host MacBook, always places `--` before `target`, and verifies remote
    /// `IOPlatformUUID` is NOT the Host Mac's own UUID before launching Erase Assistant!
    @MainActor
    static func openInteractiveSSHTerminal(host: String, adminUser: String, launchEraseAssistant: Bool) {
        guard let sshCmd = buildInteractiveSSHTerminalCommand(
            host: host,
            adminUser: adminUser,
            launchEraseAssistant: launchEraseAssistant
        ) else {
            return
        }
        let escaped = sshCmd
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "tell application \"Terminal\"\nactivate\ndo script \"\(escaped)\"\nend tell"
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", script]
        try? proc.run()
    }

    // MARK: - Sync Subprocess Helpers

    private nonisolated static func runRead(_ executable: String, _ arguments: [String]) -> String {
        runCommand(executable, arguments, timeout: 8).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated static func runCommand(
        _ executable: String,
        _ arguments: [String],
        timeout: TimeInterval = 12,
        environment: [String: String]? = nil,
        registry: OOBEActiveProcessRegistry? = nil
    ) -> (exitCode: Int32, stdout: String, stderr: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        if let environment {
            proc.environment = environment
        }
        proc.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        do {
            try proc.run()
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForWriting.close()
        } catch {
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForWriting.close()
            try? outPipe.fileHandleForReading.close()
            try? errPipe.fileHandleForReading.close()
            return (1, "", error.localizedDescription)
        }

        let regID = registry?.register(proc)
        defer {
            if let regID {
                registry?.unregister(regID)
            }
        }

        let outBox = OSAllocatedUnfairLock(initialState: Data())
        let errBox = OSAllocatedUnfairLock(initialState: Data())
        let readGroup = DispatchGroup()

        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let d = (try? outPipe.fileHandleForReading.readToEnd()) ?? Data()
            try? outPipe.fileHandleForReading.close()
            outBox.withLock { $0 = d }
            readGroup.leave()
        }
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let d = (try? errPipe.fileHandleForReading.readToEnd()) ?? Data()
            try? errPipe.fileHandleForReading.close()
            errBox.withLock { $0 = d }
            readGroup.leave()
        }

        let exitSem = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            proc.waitUntilExit()
            exitSem.signal()
        }

        var didTimeout = false
        if exitSem.wait(timeout: .now() + timeout) == .timedOut {
            didTimeout = true
            proc.terminate()
            if exitSem.wait(timeout: .now() + 1.0) == .timedOut && proc.isRunning {
                kill(proc.processIdentifier, SIGKILL)
                _ = exitSem.wait(timeout: .now() + 1.0)
            }
        }
        _ = readGroup.wait(timeout: .now() + 2.0)

        let outData = outBox.withLock { $0 }
        let errData = errBox.withLock { $0 }
        let exitCode: Int32 = proc.isRunning ? -15 : (didTimeout ? -15 : proc.terminationStatus)

        return (
            exitCode,
            String(data: outData, encoding: .utf8) ?? "",
            String(data: errData, encoding: .utf8) ?? ""
        )
    }
}
