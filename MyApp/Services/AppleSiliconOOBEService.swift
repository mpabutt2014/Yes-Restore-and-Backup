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
        diskutil apfs listUsers / 2>/dev/null | grep -E "User |Volume Owner|Type:" || true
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
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let hostUUID = HostMachineProtection.hostPlatformUUID

        let remoteCmd = """
        REMOTE_UUID="$(ioreg -rd1 -c IOPlatformExpertDevice 2>/dev/null | awk -F'"' '/IOPlatformUUID/{print $4; exit}')"; \
        if [ -n "\(hostUUID)" ] && [ "$REMOTE_UUID" = "\(hostUUID)" ]; then echo "[ERROR] Blocked by Host MacBook Protection: SSH target resolved to this Host MacBook (matching IOPlatformUUID). Refusing to launch Erase Assistant."; exit 99; fi; \
        if [ "$(uname -m)" != "arm64" ]; then echo "[ERROR] Target is not Apple Silicon ($(uname -m))."; exit 1; fi; \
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

    nonisolated private func runRemoteSSHCommand(
        title: String,
        host: String,
        adminUser: String,
        remoteCommand: String,
        onLine: @escaping @Sendable (String) -> Void
    ) async -> (success: Bool, message: String) {
        await Task.detached(priority: .userInitiated) {
            onLine("======================================================================")
            onLine("  \(title)")
            onLine("======================================================================")
            let args = Self.buildRemoteSSHArguments(host: host, adminUser: adminUser, remoteCommand: remoteCommand)
            onLine("[INFO] Connecting via SSH to \(adminUser.isEmpty ? host : "\(adminUser)@\(host)")...")
            let res = Self.runCommand("/usr/bin/ssh", args, timeout: 15)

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
    }

    /// Opens macOS Terminal with an interactive SSH session when password login is required on a target M-Series Mac.
    /// Rejects any address that targets the Host MacBook itself.
    @MainActor
    static func openInteractiveSSHTerminal(host: String, adminUser: String, launchEraseAssistant: Bool) {
        let check = validateRemoteTargetHost(host)
        guard check.allowed else { return }
        let cleanHost = sanitizeSingleLine(host)
        let cleanUser = sanitizeSingleLine(adminUser)
        if cleanUser.hasPrefix("-") || cleanUser.rangeOfCharacter(from: .whitespaces) != nil {
            return
        }
        let target = cleanUser.isEmpty ? cleanHost : "\(cleanUser)@\(cleanHost)"
        let sshCmd: String
        if launchEraseAssistant {
            sshCmd = "ssh -t -- \(shellQuote(target)) 'open \"/System/Library/CoreServices/Erase Assistant.app\" && echo \"Erase Assistant opened on target screen!\"'"
        } else {
            sshCmd = "ssh -- \(shellQuote(target))"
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
        timeout: TimeInterval = 12
    ) -> (exitCode: Int32, stdout: String, stderr: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        do {
            try proc.run()
        } catch {
            return (1, "", error.localizedDescription)
        }

        let outBox = OSAllocatedUnfairLock(initialState: Data())
        let errBox = OSAllocatedUnfairLock(initialState: Data())
        let readGroup = DispatchGroup()

        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let d = outPipe.fileHandleForReading.readDataToEndOfFile()
            outBox.withLock { $0 = d }
            readGroup.leave()
        }
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let d = errPipe.fileHandleForReading.readDataToEndOfFile()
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
