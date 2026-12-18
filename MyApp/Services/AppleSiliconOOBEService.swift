//
//  AppleSiliconOOBEService.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import AppKit
import Foundation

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

/// Safe Apple Silicon (M1–M4) Clean User Data & Factory OOBE ("Hello" Screen) Engine.
/// Respects Secure Enclave Volume Ownership (`LocalPolicy`) and hardware APFS keybags:
/// - Mode 1: Instant Hardware-Clean OOBE (`Erase Assistant` ~2 min, keeps OS) + `/Volumes/os/m-oobe` drive helper
///           + Safe Extra-User Cleanup (`sysadminctl -deleteUser` with sole-Volume-Owner hard block)
/// - Mode 2: Zero-Password Host-Driven Wipe via USB-C DFU (`cfgutil restore`, integrated with Tab 1)
/// - Mode 3: Remote Host -> Target OOBE over Thunderbolt Bridge / LAN SSH + Recovery Erase Mac Guide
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

    /// Evaluates whether a local user account can be safely deleted on Apple Silicon without breaking
    /// Secure Enclave Volume Ownership (`LocalPolicy`) or logging out the active session.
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
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanUser = adminUser.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = cleanUser.isEmpty ? cleanHost : "\(cleanUser)@\(cleanHost)"
        return [
            "-o", "ConnectTimeout=8",
            "-o", "BatchMode=yes",
            "-o", "StrictHostKeyChecking=accept-new",
            target,
            remoteCommand
        ]
    }

    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    // MARK: - Local On-Device Pre-Flight Check

    nonisolated func runLocalPreflight(
        onLine: @escaping @Sendable (String) -> Void
    ) async -> AppleSiliconOOBEPreflight {
        await Task.detached(priority: .userInitiated) {
            onLine("======================================================================")
            onLine("  Yes Restore & Backup — Apple Silicon OOBE & Clean User Data Pre-Flight")
            onLine("  Developed by Muhammad Muzammal Ashraf")
            onLine("======================================================================")

            let isArm = Self.runRead("/usr/bin/uname", ["-m"]) == "arm64"

            let chip = Self.runRead("/usr/sbin/sysctl", ["-n", "machdep.cpu.brand_string"])
            let model = Self.runRead("/usr/sbin/sysctl", ["-n", "hw.model"])
            let osVer = Self.runRead("/usr/bin/sw_vers", ["-productVersion"])
            let osBuild = Self.runRead("/usr/bin/sw_vers", ["-buildVersion"])
            let hasEraseApp = FileManager.default.fileExists(atPath: Self.eraseAssistantAppPath)

            onLine("[INFO] Architecture : \(isArm ? "Apple Silicon (arm64)" : "Intel (x86_64)")")
            onLine("[INFO] Chip / Model : \(chip.isEmpty ? "Unknown" : chip) (\(model.isEmpty ? "Unknown" : model))")
            onLine("[INFO] macOS Build  : macOS \(osVer) (\(osBuild))")
            onLine("[INFO] Erase Asst.  : \(hasEraseApp ? "Available (\(Self.eraseAssistantAppPath))" : "Not Found")")

            let fvOut = Self.runRead("/usr/bin/fdesetup", ["status"])
            let fvOn = fvOut.localizedCaseInsensitiveContains("FileVault is On")
            onLine("[INFO] FileVault    : \(fvOn ? "Enabled (Secure Enclave keybag active)" : "Off")")

            let battOut = Self.runRead("/usr/bin/pmset", ["-g", "batt"])
            let acConnected = battOut.localizedCaseInsensitiveContains("AC Power")
            var batteryPct: Int?
            if let regex = try? NSRegularExpression(pattern: #"(\d{1,3})%"#),
               let m = regex.firstMatch(in: battOut, range: NSRange(battOut.startIndex..., in: battOut)),
               let r = Range(m.range(at: 1), in: battOut) {
                batteryPct = Int(battOut[r])
            }
            let powerSummary = acConnected
                ? "AC Power Connected\(batteryPct.map { " (\($0)%)" } ?? "")"
                : "Battery Power\(batteryPct.map { " (\($0)%)" } ?? "")"
            onLine("[INFO] Power State  : \(powerSummary)")

            let nvramOut = Self.runRead("/usr/sbin/nvram", ["-p"])
            let findMy = nvramOut.contains("fmm-mobileme-token-FMM")
            if findMy {
                onLine("[WARN] Find My Mac / Activation Lock token detected in NVRAM — sign out of iCloud / Apple Account during Erase Assistant.")
            } else {
                onLine("[INFO] Find My Mac  : No active Find My token detected in NVRAM.")
            }

            // Volume Owners & Local Accounts (>= UID 500)
            let apfsUsersOut = Self.runRead("/usr/sbin/diskutil", ["apfs", "listUsers", "/"])
            let ownerUUIDs = Self.parseAPFSVolumeOwnerUUIDs(from: apfsUsersOut)
            let currentUser = NSUserName()
            let dsclList = Self.runRead("/usr/bin/dscl", [".", "-list", "/Users", "UniqueID"])

            var users: [AppleSiliconLocalUserInfo] = []
            for rawLine in dsclList.components(separatedBy: .newlines) {
                let parts = rawLine.split(whereSeparator: { $0.isWhitespace })
                guard parts.count >= 2, let uid = Int(parts[1]), uid >= 500 else { continue }
                let uname = String(parts[0])
                guard !uname.hasPrefix("_") else { continue }

                let uuidRaw = Self.runRead("/usr/bin/dscl", [".", "-read", "/Users/\(uname)", "GeneratedUID"])
                    .replacingOccurrences(of: "GeneratedUID:", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .uppercased()
                let realNameRaw = Self.runRead("/usr/bin/dscl", [".", "-read", "/Users/\(uname)", "RealName"])
                    .replacingOccurrences(of: "RealName:", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let homeRaw = Self.runRead("/usr/bin/dscl", [".", "-read", "/Users/\(uname)", "NFSHomeDirectory"])
                    .replacingOccurrences(of: "NFSHomeDirectory:", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)

                let isOwner = !uuidRaw.isEmpty && ownerUUIDs.contains(uuidRaw)
                users.append(
                    AppleSiliconLocalUserInfo(
                        username: uname,
                        realName: realNameRaw.isEmpty ? uname : realNameRaw,
                        uid: uid,
                        generatedUUID: uuidRaw,
                        homePath: homeRaw.isEmpty ? "/Users/\(uname)" : homeRaw,
                        isVolumeOwner: isOwner,
                        isCurrentUser: (uname == currentUser)
                    )
                )
            }
            users.sort { $0.uid < $1.uid }

            for u in users {
                var flags: [String] = []
                if u.isVolumeOwner { flags.append("Volume Owner") }
                if u.isCurrentUser { flags.append("Active Session") }
                let tag = flags.isEmpty ? "Standard/Secondary" : flags.joined(separator: ", ")
                onLine("[INFO] Local Account: \(u.username) (UID \(u.uid)) — \(tag)")
            }

            var warnings: [String] = []
            if !isArm {
                warnings.append("This Mac is running on Intel hardware. Local Apple Silicon Erase Assistant runs on M1–M4 Macs; for Intel targets use Target Disk Restore -> Clean User Data & Sysprep.")
            }
            if !hasEraseApp {
                warnings.append("Erase Assistant.app was not found (requires macOS 12 Monterey or newer on Apple Silicon).")
            }
            if !acConnected, let pct = batteryPct, pct < 30 {
                warnings.append("Battery is at \(pct)% without AC power. Connect power before erasing.")
            }
            if findMy {
                warnings.append("Find My Mac token detected — ensure Apple Account password is available or Activation Lock is disabled before wiping.")
            }
            if users.filter(\.isVolumeOwner).isEmpty && isArm {
                warnings.append("No APFS Volume Owner detected on '/'. Use DFU Restore if Erase Assistant refuses to run.")
            }

            for w in warnings {
                onLine("[WARN] \(w)")
            }
            onLine("[DONE] Pre-flight inspection complete (\(users.count) local account(s), \(users.filter(\.isVolumeOwner).count) Volume Owner(s)).")

            return AppleSiliconOOBEPreflight(
                isAppleSilicon: isArm,
                chipName: chip.isEmpty ? (isArm ? "Apple Silicon" : "Intel") : chip,
                modelIdentifier: model,
                osVersion: osVer,
                osBuild: osBuild,
                eraseAssistantInstalled: hasEraseApp,
                eraseAssistantPath: Self.eraseAssistantAppPath,
                fileVaultEnabled: fvOn,
                acPowerConnected: acConnected,
                batteryPercent: batteryPct,
                findMyActive: findMy,
                localUsers: users,
                warnings: warnings
            )
        }.value
    }

    // MARK: - Mode 1A: Launch Official Apple Erase Assistant (Hardware-Clean 2-Min OOBE)

    nonisolated func launchLocalEraseAssistant(
        onLine: @escaping @Sendable (String) -> Void
    ) async -> (success: Bool, message: String) {
        await Task.detached(priority: .userInitiated) {
            onLine("[1/2] Verifying Apple Erase Assistant binary...")
            guard FileManager.default.fileExists(atPath: Self.eraseAssistantAppPath) else {
                let msg = "Erase Assistant.app not found at \(Self.eraseAssistantAppPath). Requires Apple Silicon with macOS 12+."
                onLine("[ERROR] \(msg)")
                return (false, msg)
            }
            onLine("[2/2] Launching Apple Erase All Content & Settings (Secure Enclave Factory OOBE)...")
            let res = Self.runCommand("/usr/bin/open", [Self.eraseAssistantAppPath])
            if res.exitCode == 0 {
                let msg = "Erase Assistant launched. Authenticate with the admin password to cryptographically shred user data and reboot cleanly to the 'Hello' screen (~2 min)."
                onLine("[DONE] \(msg)")
                return (true, msg)
            } else {
                let fallback = Self.runCommand("/usr/bin/open", ["-b", "com.apple.Erase-Assistant"])
                if fallback.exitCode == 0 {
                    let msg = "Erase Assistant launched via bundle ID."
                    onLine("[DONE] \(msg)")
                    return (true, msg)
                }
                let err = res.stderr.isEmpty ? "Failed to launch Erase Assistant (exit \(res.exitCode))." : res.stderr
                onLine("[ERROR] \(err)")
                return (false, err)
            }
        }.value
    }

    // MARK: - Mode 1B: Safe Extra User Account Removal (Preserves Volume Ownership)

    nonisolated func deleteExtraLocalUser(
        user: AppleSiliconLocalUserInfo,
        allUsers: [AppleSiliconLocalUserInfo],
        onLine: @escaping @Sendable (String) -> Void
    ) async -> (success: Bool, message: String) {
        let guardResult = Self.canSafelyDeleteUser(user, allUsers: allUsers)
        guard guardResult.allowed else {
            onLine("[ERROR] \(guardResult.reason)")
            return (false, guardResult.reason)
        }

        return await Task.detached(priority: .userInitiated) {
            onLine("======================================================================")
            onLine("  Apple Silicon Safe Extra-User Cleanup: \(user.username)")
            onLine("======================================================================")
            onLine("[1/2] Requesting administrator authorization for sysadminctl -deleteUser \(user.username)...")

            let shellCmd = Self.buildSysadminctlDeleteShellCommand(username: user.username)
            let res = await AppleSiliconService.runPrivilegedShellCommand(
                shellCmd,
                prompt: "Yes Restore & Backup needs administrator permission to remove secondary account '\(user.username)' and its home folder."
            )

            for line in (res.stdout + "\n" + res.stderr).components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    onLine(trimmed)
                }
            }

            if res.exitCode == 0 {
                let msg = "Removed secondary account '\(user.username)' cleanly while preserving Apple Silicon Volume Ownership."
                onLine("[DONE] \(msg)")
                return (true, msg)
            }
            if res.stderr.localizedCaseInsensitiveContains("user canceled") || res.stderr.contains("-128") {
                let msg = "Administrator prompt canceled."
                onLine("[WARN] \(msg)")
                return (false, msg)
            }
            let err = "sysadminctl failed with exit code \(res.exitCode)."
            onLine("[ERROR] \(err)")
            return (false, err)
        }.value
    }

    // MARK: - Mode 1C: Deploy /Volumes/<drive>/m-oobe + Clickable Bench Helper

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
                let msg = "Deployed M-Series OOBE bench helpers to \(drivePath). Plug this drive into any booted M-Series Mac and double-click 'M-Series OOBE Reset.command'."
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
        # Double-click on any booted Apple Silicon (M1-M4) Mac to run pre-flight & launch Factory 'Hello' Reset
        DIR="$(cd "$(dirname "$0")" && pwd)"
        "$DIR/m-oobe"
        """
    }

    // MARK: - Mode 3: Remote Host -> Target OOBE over Thunderbolt Bridge / LAN SSH

    nonisolated func runRemoteSSHInspect(
        host: String,
        adminUser: String,
        onLine: @escaping @Sendable (String) -> Void
    ) async -> (success: Bool, message: String) {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanHost.isEmpty else {
            let msg = "Enter the target M-Series Mac's hostname or IP address (e.g., MacBook-Pro.local or Thunderbolt Bridge IP)."
            onLine("[ERROR] \(msg)")
            return (false, msg)
        }

        let remoteCmd = """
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
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanHost.isEmpty else {
            let msg = "Enter the target M-Series Mac's hostname or IP address first."
            onLine("[ERROR] \(msg)")
            return (false, msg)
        }

        let remoteCmd = """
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
    @MainActor
    static func openInteractiveSSHTerminal(host: String, adminUser: String, launchEraseAssistant: Bool) {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanUser = adminUser.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanHost.isEmpty else { return }
        let target = cleanUser.isEmpty ? cleanHost : "\(cleanUser)@\(cleanHost)"
        let sshCmd: String
        if launchEraseAssistant {
            sshCmd = "ssh -t \(shellQuote(target)) 'open \"/System/Library/CoreServices/Erase Assistant.app\" && echo \"Erase Assistant opened on target screen!\"'"
        } else {
            sshCmd = "ssh \(shellQuote(target))"
        }
        let escaped = sshCmd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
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
            return (127, "", error.localizedDescription)
        }

        let deadline = Date().addingTimeInterval(timeout)
        while proc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if proc.isRunning {
            proc.terminate()
            return (124, "", "Timed out after \(Int(timeout))s")
        }

        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        return (
            proc.terminationStatus,
            String(data: outData, encoding: .utf8) ?? "",
            String(data: errData, encoding: .utf8) ?? ""
        )
    }
}
