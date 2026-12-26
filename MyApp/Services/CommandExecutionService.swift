//
//  CommandExecutionService.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import AppKit
import Darwin
import Foundation
import os

nonisolated enum EngineStreamEvent: Sendable, Equatable {
    case step(phase: String, message: String)
    case progress(percent: Double, message: String)
    case info(String)
    case warning(String)
    case error(String)
    case done(String)
    case auditCSVRow(String)
    case rawLine(String)

    nonisolated static func parse(line: String) -> EngineStreamEvent {
        let trimmed = line.trimmingCharacters(in: .newlines)
        if trimmed.hasPrefix("@@STEP|") {
            let parts = trimmed.dropFirst(7).split(separator: "|", maxSplits: 1).map(String.init)
            return .step(phase: parts.first ?? "", message: parts.count > 1 ? parts[1] : "")
        }
        if trimmed.hasPrefix("@@PROGRESS|") {
            let parts = trimmed.dropFirst(11).split(separator: "|", maxSplits: 1).map(String.init)
            let pct = Double(parts.first ?? "0") ?? 0
            return .progress(percent: min(max(pct / 100.0, 0), 1), message: parts.count > 1 ? parts[1] : "")
        }
        if trimmed.hasPrefix("@@INFO|") {
            return .info(String(trimmed.dropFirst(7)))
        }
        if trimmed.hasPrefix("@@WARN|") {
            return .warning(String(trimmed.dropFirst(7)))
        }
        if trimmed.hasPrefix("@@ERROR|") {
            return .error(String(trimmed.dropFirst(8)))
        }
        if trimmed.hasPrefix("@@DONE|") {
            return .done(String(trimmed.dropFirst(7)))
        }
        if trimmed.hasPrefix("@@AUDIT|") {
            return .auditCSVRow(String(trimmed.dropFirst(8)))
        }
        return .rawLine(trimmed)
    }
}

nonisolated struct EngineBatchJobSpec: Sendable {
    let jobID: UUID
    let arguments: [String]
}

/// Native AppKit administrator authentication & Full Disk Access pre-flight guard.
/// Elevates via direct child `/usr/bin/sudo` (either passwordless Zero-Prompt runner or `-k -S -p ""`)
/// instead of `osascript ... with administrator privileges` (`com.apple.authtrampoline`) so macOS
/// preserves `Yes Restore & Backup.app` as the TCC Responsible Process and inherits Full Disk Access.
enum AdminElevationPrompt {
    @MainActor
    static func confirmFullDiskAccessIfNeeded() -> Bool {
        if PermissionManagerService.checkFullDiskAccess() {
            return true
        }

        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Full Disk Access Required for macOS Disk Operations"
        alert.informativeText = """
        macOS blocks Apple Software Restore (asr) and raw disk access (/dev/disk*) with 'Resource busy' or 'Operation not permitted' unless Yes Restore & Backup has Full Disk Access.

        To enable (takes 10 seconds):
        1. Click "Open Full Disk Access Settings" below
        2. If "Yes Restore & Backup" is already listed from an older version, select it and click "–" to remove it
        3. Click "+" and add Yes Restore & Backup.app, then quit & reopen the app.
        """
        alert.addButton(withTitle: "Open Full Disk Access Settings")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Continue Anyway")

        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                NSWorkspace.shared.open(url)
            }
            return false
        case .alertThirdButtonReturn:
            return true
        default:
            return false
        }
    }

    @MainActor private static var isPromptActive = false
    @MainActor private static var promptWaiters: [CheckedContinuation<Void, Never>] = []

    /// Prompts for the macOS administrator password with a native secure text field and validates it
    /// against `/usr/bin/sudo -k -S -p "" -v` before returning. When `offerEnableZeroPrompt` is true
    /// and One-Time Zero-Prompt Access is not yet enabled, offers an inline checkbox to install it
    /// immediately so future backups, restores, and DFU operations run with zero prompts.
    /// Serialized on MainActor so simultaneous multi-function launches never collide on modal alerts.
    @MainActor
    static func requestValidatedAdminPassword(
        reason: String,
        offerEnableZeroPrompt: Bool = false
    ) async -> String? {
        while isPromptActive {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                promptWaiters.append(continuation)
            }
        }
        isPromptActive = true
        defer {
            isPromptActive = false
            if !promptWaiters.isEmpty {
                let next = promptWaiters.removeFirst()
                next.resume()
            }
        }
        let shouldShowCheckbox = offerEnableZeroPrompt && !ZeroPromptAuthService.isActive()
        var lastError: String? = nil

        for attempt in 1...3 {
            NSApp.activate()
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = "Administrator Authentication Required"
            if let lastError {
                alert.informativeText = "\(reason)\n\n\(lastError) (Attempt \(attempt) of 3)"
            } else {
                alert.informativeText = "\(reason)\n\nEnter your macOS login password. Elevation uses direct sudo so Full Disk Access is preserved for asr and disk imaging."
            }

            let secureField = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
            secureField.placeholderString = "Administrator Password"

            var enableZeroPromptCheckbox: NSButton?
            if shouldShowCheckbox {
                let container = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 54))
                secureField.frame = NSRect(x: 0, y: 28, width: 340, height: 24)
                let checkbox = NSButton(
                    checkboxWithTitle: "Enable One-Time Access (never ask again)",
                    target: nil,
                    action: nil
                )
                checkbox.frame = NSRect(x: 0, y: 2, width: 340, height: 20)
                checkbox.state = .on
                container.addSubview(secureField)
                container.addSubview(checkbox)
                alert.accessoryView = container
                enableZeroPromptCheckbox = checkbox
            } else {
                alert.accessoryView = secureField
            }

            alert.addButton(withTitle: "Authenticate")
            alert.addButton(withTitle: "Cancel")
            alert.window.initialFirstResponder = secureField

            let response = alert.runModal()
            guard response == .alertFirstButtonReturn else {
                return nil
            }

            let candidate = secureField.stringValue
            secureField.stringValue = ""
            guard !candidate.isEmpty else {
                lastError = "Password cannot be empty."
                continue
            }

            let isValid = await Task.detached(priority: .userInitiated) {
                Self.validateSudoPassword(candidate)
            }.value

            if isValid {
                if enableZeroPromptCheckbox?.state == .on {
                    _ = await ZeroPromptAuthService.install(adminPassword: candidate)
                }
                return candidate
            }
            lastError = "Incorrect administrator password. Please try again."
        }

        return nil
    }

    nonisolated static func validateSudoPassword(_ password: String) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        process.arguments = ["-k", "-S", "-p", "", "-v"]
        let inPipe = Pipe()
        process.standardInput = inPipe
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            if let data = (password + "\n").data(using: .utf8) {
                try? inPipe.fileHandleForWriting.write(contentsOf: data)
            }
            try? inPipe.fileHandleForWriting.close()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            try? inPipe.fileHandleForWriting.close()
            return false
        }
    }

    nonisolated static func sudoArguments(forScriptPath scriptPath: String) -> [String] {
        ["-k", "-S", "-p", "", "--", "/bin/zsh", "-f", scriptPath]
    }
}

/// Executes the bundled `macdeploy.sh` engine with live streaming output, supporting both
/// single jobs and single-prompt/zero-prompt multi-Mac parallel batches with TCC-preserving `sudo`.
actor CommandExecutionService {
    private var activeProcesses: [UUID: Process] = [:]
    private var singleCancelFlags: [UUID: URL] = [:]
    private var batchCancelFlags: [UUID: URL] = [:]
    private var batchProcesses: [UUID: Process] = [:]
    private let pendingCancelledJobIDs = OSAllocatedUnfairLock(initialState: Set<UUID>())

    nonisolated private func markPendingCancelled(_ id: UUID) {
        pendingCancelledJobIDs.withLock { _ = $0.insert(id) }
    }

    nonisolated private func consumePendingCancelled(_ id: UUID) -> Bool {
        pendingCancelledJobIDs.withLock { $0.remove(id) != nil }
    }

    nonisolated private static func collectDescendantPIDs(of rootPID: pid_t) -> [pid_t] {
        guard rootPID > 1 else { return [] }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        proc.arguments = ["-P", String(rootPID)]
        proc.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            try? pipe.fileHandleForWriting.close()
            let data = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
            try? pipe.fileHandleForReading.close()
            proc.waitUntilExit()
            let direct = (String(data: data, encoding: .utf8) ?? "")
                .components(separatedBy: .whitespacesAndNewlines)
                .compactMap { pid_t($0) }
                .filter { $0 > 1 && $0 != rootPID }
            var all: [pid_t] = []
            for child in direct {
                all.append(contentsOf: collectDescendantPIDs(of: child))
                all.append(child)
            }
            return all
        } catch {
            try? pipe.fileHandleForWriting.close()
            try? pipe.fileHandleForReading.close()
            return []
        }
    }

    nonisolated private static func terminateProcessTree(_ process: Process) {
        guard process.isRunning else { return }
        let rootPID = process.processIdentifier
        guard rootPID > 1 else {
            process.terminate()
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let initialTree = collectDescendantPIDs(of: rootPID) + [rootPID]
            for pid in initialTree {
                _ = Darwin.kill(pid, SIGTERM)
            }
            let deadline = Date().addingTimeInterval(3.0)
            while Date() < deadline {
                let alive = (collectDescendantPIDs(of: rootPID) + [rootPID]).filter {
                    Darwin.kill($0, 0) == 0
                }
                if alive.isEmpty { return }
                Thread.sleep(forTimeInterval: 0.15)
            }
            let survivors = collectDescendantPIDs(of: rootPID) + [rootPID]
            for pid in survivors where Darwin.kill(pid, 0) == 0 {
                _ = Darwin.kill(pid, SIGKILL)
            }
        }
    }

    func cancelJob(id: UUID) {
        if let flagURL = batchCancelFlags[id] {
            FileManager.default.createFile(atPath: flagURL.path, contents: Data("1".utf8))
            batchCancelFlags.removeValue(forKey: id)
            return
        }
        if let flagURL = singleCancelFlags[id] {
            FileManager.default.createFile(atPath: flagURL.path, contents: Data("1".utf8))
            singleCancelFlags.removeValue(forKey: id)
            let proc = activeProcesses[id]
            Task {
                try? await Task.sleep(for: .milliseconds(5500))
                if let proc, proc.isRunning {
                    proc.terminate()
                }
            }
            return
        }
        if let proc = activeProcesses[id] {
            if proc.isRunning {
                Self.terminateProcessTree(proc)
            }
            activeProcesses.removeValue(forKey: id)
            return
        }
        // Job has not registered its process/flag yet (e.g. awaiting actor turn or auth dialog).
        markPendingCancelled(id)
    }

    func cancelAllProcesses() {
        let privilegedSingleIDs = Set(singleCancelFlags.keys)
        let hadPrivilegedFlags = !batchCancelFlags.isEmpty || !singleCancelFlags.isEmpty
        for (_, flagURL) in batchCancelFlags {
            FileManager.default.createFile(atPath: flagURL.path, contents: Data("1".utf8))
        }
        batchCancelFlags.removeAll()
        for (_, flagURL) in singleCancelFlags {
            FileManager.default.createFile(atPath: flagURL.path, contents: Data("1".utf8))
        }
        singleCancelFlags.removeAll()

        var privilegedActive: [Process] = []
        var unprivilegedActive: [Process] = []
        for (id, proc) in activeProcesses {
            if privilegedSingleIDs.contains(id) {
                privilegedActive.append(proc)
            } else {
                unprivilegedActive.append(proc)
            }
        }
        activeProcesses.removeAll()
        let remainingBatch = Array(batchProcesses.values)
        batchProcesses.removeAll()

        for proc in unprivilegedActive where proc.isRunning {
            Self.terminateProcessTree(proc)
        }

        if hadPrivilegedFlags {
            Task {
                try? await Task.sleep(for: .milliseconds(5500))
                for proc in privilegedActive where proc.isRunning {
                    proc.terminate()
                }
                for proc in remainingBatch where proc.isRunning {
                    proc.terminate()
                }
            }
        } else {
            for proc in privilegedActive where proc.isRunning {
                proc.terminate()
            }
            for proc in remainingBatch where proc.isRunning {
                proc.terminate()
            }
        }
    }

    func cancelActiveProcess() {
        cancelAllProcesses()
    }

    /// Runs the bundled `macdeploy.sh` script with optional administrator elevation.
    func runBundledEngine(
        jobID: UUID = UUID(),
        arguments: [String],
        requiresAdmin: Bool,
        onEvent: @escaping @Sendable (EngineStreamEvent) -> Void
    ) async -> Int32 {
        if consumePendingCancelled(jobID) || Task.isCancelled {
            onEvent(.warning("Operation cancelled before launch."))
            return 143
        }

        guard let scriptURL = Bundle.main.url(forResource: "macdeploy", withExtension: "sh") else {
            onEvent(.error("Bundled macdeploy.sh engine not found inside app resources."))
            return 127
        }

        if requiresAdmin {
            return await runPrivileged(jobID: jobID, scriptPath: scriptURL.path, arguments: arguments, onEvent: onEvent)
        } else {
            return await runUnprivileged(
                jobID: jobID,
                executable: "/bin/zsh",
                arguments: ["-f", scriptURL.path] + arguments,
                onEvent: onEvent
            )
        }
    }

    /// Runs multiple `macdeploy.sh` jobs concurrently. When `requiresAdmin == true` and more than 1 job
    /// is queued, uses One-Time Zero-Prompt Access automatically if installed (zero password popups!),
    /// or launches all jobs inside ONE single TCC-preserving `sudo` invocation.
    func runBundledEngineBatch(
        specs: [EngineBatchJobSpec],
        requiresAdmin: Bool,
        onEvent: @escaping @Sendable (UUID, EngineStreamEvent) -> Void,
        onJobFinished: @escaping @Sendable (UUID, Int32) -> Void
    ) async {
        guard !specs.isEmpty else { return }

        var activeSpecs: [EngineBatchJobSpec] = []
        for spec in specs {
            if consumePendingCancelled(spec.jobID) || Task.isCancelled {
                onEvent(spec.jobID, .warning("Operation cancelled before launch."))
                onJobFinished(spec.jobID, 143)
            } else {
                activeSpecs.append(spec)
            }
        }
        guard !activeSpecs.isEmpty else { return }

        if activeSpecs.count == 1, let only = activeSpecs.first {
            let code = await runBundledEngine(
                jobID: only.jobID,
                arguments: only.arguments,
                requiresAdmin: requiresAdmin
            ) { event in
                onEvent(only.jobID, event)
            }
            onJobFinished(only.jobID, code)
            return
        }

        guard let scriptURL = Bundle.main.url(forResource: "macdeploy", withExtension: "sh") else {
            for spec in activeSpecs {
                onEvent(spec.jobID, .error("Bundled macdeploy.sh engine not found inside app resources."))
                onJobFinished(spec.jobID, 127)
            }
            return
        }

        if !requiresAdmin {
            await withTaskGroup(of: Void.self) { group in
                for spec in activeSpecs {
                    group.addTask {
                        let code = await self.runUnprivileged(
                            jobID: spec.jobID,
                            executable: "/bin/zsh",
                            arguments: ["-f", scriptURL.path] + spec.arguments
                        ) { event in
                            onEvent(spec.jobID, event)
                        }
                        onJobFinished(spec.jobID, code)
                    }
                }
            }
            return
        }

        let fdaProceed = await AdminElevationPrompt.confirmFullDiskAccessIfNeeded()
        guard fdaProceed else {
            for spec in activeSpecs {
                onEvent(spec.jobID, .warning("Operation paused — enable Full Disk Access for Yes Restore & Backup in System Settings and relaunch the app."))
                onJobFinished(spec.jobID, 126)
            }
            return
        }

        let (zpActive, bundleIssue) = await Task.detached(priority: .userInitiated) {
            let active = ZeroPromptAuthService.isActive()
            let issue = ZeroPromptAuthService.currentBundleCompatibilityIssue()
            return (active, issue)
        }.value

        var useZeroPrompt = zpActive && (bundleIssue == nil)
        if zpActive, let bundleIssue {
            for spec in activeSpecs {
                onEvent(spec.jobID, .info("Skipping Zero-Prompt runner (\(bundleIssue)) — using direct TCC-preserving administrator elevation."))
            }
        }

        var adminPassword: String? = nil
        if !useZeroPrompt {
            guard let pw = await AdminElevationPrompt.requestValidatedAdminPassword(
                reason: "Authorize parallel macOS restore/imaging batch (\(activeSpecs.count) jobs).",
                offerEnableZeroPrompt: bundleIssue == nil
            ) else {
                for spec in activeSpecs {
                    onEvent(spec.jobID, .warning("Administrator authorization cancelled by user."))
                    onJobFinished(spec.jobID, 128)
                }
                return
            }
            adminPassword = pw
            if bundleIssue == nil {
                useZeroPrompt = await Task.detached(priority: .userInitiated) {
                    ZeroPromptAuthService.isActive() && ZeroPromptAuthService.currentBundleCompatibilityIssue() == nil
                }.value
            }
        }

        // Re-check pending cancellations after async auth prompts
        var launchSpecs: [EngineBatchJobSpec] = []
        for spec in activeSpecs {
            if consumePendingCancelled(spec.jobID) || Task.isCancelled {
                onEvent(spec.jobID, .warning("Operation cancelled before launch."))
                onJobFinished(spec.jobID, 143)
            } else {
                launchSpecs.append(spec)
            }
        }
        guard !launchSpecs.isEmpty else { return }

        // Single-prompt / Zero-Prompt privileged parallel batch coordinator via direct TCC-preserving sudo
        let batchID = UUID()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("YesRestoreBatch-\(batchID.uuidString)", isDirectory: true)
        let coordinatorURL = tempDir.appendingPathComponent("batch_runner.sh")

        var jobLogURLs: [UUID: URL] = [:]
        var jobExitURLs: [UUID: URL] = [:]
        var jobCancelURLs: [UUID: URL] = [:]
        var scriptLines: [String] = [
            "#!/bin/zsh -f",
            ZeroPromptAuthService.whitelistedScriptHeader,
            "export PATH=\"/usr/sbin:/usr/bin:/sbin:/bin\"",
            "typeset -A CHILD_PIDS",
            "typeset -A CANCEL_FLAGS",
            "typeset -A CANCEL_TICKS",
            "typeset -A EXIT_FILES",
            "kill_tree() {",
            "  local target_pid=\"$1\" sig=\"${2:-TERM}\"",
            "  local child",
            "  for child in $(/usr/bin/pgrep -P \"$target_pid\" 2>/dev/null || true); do",
            "    kill_tree \"$child\" \"$sig\"",
            "  done",
            "  /bin/kill -\"$sig\" \"$target_pid\" 2>/dev/null || true",
            "}",
            "cleanup_children() {",
            "  for k in ${(k)CHILD_PIDS}; do",
            "    kill_tree \"${CHILD_PIDS[$k]}\" TERM",
            "  done",
            "}",
            "trap cleanup_children INT TERM"
        ]

        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tempDir.path)

            for (index, spec) in launchSpecs.enumerated() {
                let key = "job_\(index)"
                let logURL = tempDir.appendingPathComponent("stream_\(spec.jobID.uuidString).log")
                let exitURL = tempDir.appendingPathComponent("exit_\(spec.jobID.uuidString).code")
                let exitTmpURL = tempDir.appendingPathComponent("exit_\(spec.jobID.uuidString).code.tmp")
                let cancelURL = tempDir.appendingPathComponent("cancel_\(spec.jobID.uuidString).flag")
                FileManager.default.createFile(atPath: logURL.path, contents: nil, attributes: [.posixPermissions: 0o600])

                jobLogURLs[spec.jobID] = logURL
                jobExitURLs[spec.jobID] = exitURL
                jobCancelURLs[spec.jobID] = cancelURL
                batchCancelFlags[spec.jobID] = cancelURL

                let quotedArgs = ([scriptURL.path] + spec.arguments).map { Self.shellQuote($0) }.joined(separator: " ")
                let qLog = Self.shellQuote(logURL.path)
                let qExit = Self.shellQuote(exitURL.path)
                let qExitTmp = Self.shellQuote(exitTmpURL.path)
                let qCancel = Self.shellQuote(cancelURL.path)

                scriptLines.append("(")
                scriptLines.append("  /bin/zsh -f \(quotedArgs) >> \(qLog) 2>&1")
                scriptLines.append("  rc=$?")
                scriptLines.append("  printf '%s\\n' \"$rc\" > \(qExitTmp) && /bin/mv -f \(qExitTmp) \(qExit)")
                scriptLines.append(") &")
                scriptLines.append("CHILD_PIDS[\(key)]=$!")
                scriptLines.append("CANCEL_FLAGS[\(key)]=\(qCancel)")
                scriptLines.append("EXIT_FILES[\(key)]=\(qExit)")
            }

            scriptLines.append("""
            while true; do
              alive=0
              for k in ${(k)CHILD_PIDS}; do
                pid="${CHILD_PIDS[$k]}"
                if /bin/kill -0 "$pid" 2>/dev/null; then
                  alive=1
                  if [[ -f "${CANCEL_FLAGS[$k]}" ]]; then
                    ticks="${CANCEL_TICKS[$k]:-0}"
                    if (( ticks == 0 )); then
                      kill_tree "$pid" TERM
                      printf '%s\\n' "143" > "${EXIT_FILES[$k]}.tmp" && /bin/mv -f "${EXIT_FILES[$k]}.tmp" "${EXIT_FILES[$k]}"
                    elif (( ticks >= 15 )); then
                      kill_tree "$pid" KILL
                    fi
                    CANCEL_TICKS[$k]=$(( ticks + 1 ))
                  fi
                fi
              done
              [[ "$alive" -eq 0 ]] && break
              /bin/sleep 0.35
            done
            wait || true
            exit 0
            """)

            try scriptLines.joined(separator: "\n").write(to: coordinatorURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: coordinatorURL.path)
        } catch {
            for spec in launchSpecs {
                batchCancelFlags.removeValue(forKey: spec.jobID)
                onEvent(spec.jobID, .error("Failed to prepare privileged batch runner: \(error.localizedDescription)"))
                onJobFinished(spec.jobID, 1)
            }
            try? FileManager.default.removeItem(at: tempDir)
            return
        }

        defer {
            for spec in launchSpecs {
                batchCancelFlags.removeValue(forKey: spec.jobID)
            }
            try? FileManager.default.removeItem(at: tempDir)
        }

        let notifiedSet = OSAllocatedUnfairLock(initialState: Set<UUID>())
        let markFinishedOnce: @Sendable (UUID, Int32) -> Void = { id, code in
            let inserted = notifiedSet.withLock { $0.insert(id).inserted }
            if inserted {
                onJobFinished(id, code)
            }
        }

        let logSnapshot = jobLogURLs
        let exitSnapshot = jobExitURLs
        let specsSnapshot = launchSpecs
        let offsetsLock = OSAllocatedUnfairLock(initialState: [UUID: UInt64]())
        let partialBuffersLock = OSAllocatedUnfairLock(initialState: [UUID: String]())

        let drainBatchLogs: @Sendable () -> Void = {
            for spec in specsSnapshot {
                if let logURL = logSnapshot[spec.jobID],
                   let handle = try? FileHandle(forReadingFrom: logURL) {
                    let off = offsetsLock.withLock { $0[spec.jobID] ?? 0 }
                    try? handle.seek(toOffset: off)
                    let data = handle.readDataToEndOfFile()
                    try? handle.close()
                    if !data.isEmpty {
                        offsetsLock.withLock { $0[spec.jobID] = off + UInt64(data.count) }
                        let chunk = String(decoding: data, as: UTF8.self)
                        let completedLines: [String] = partialBuffersLock.withLock { buffers in
                            let combined = (buffers[spec.jobID] ?? "") + chunk
                            let normalized = combined.replacingOccurrences(of: "\r\n", with: "\n")
                            var parts = normalized.components(separatedBy: "\n")
                            if normalized.hasSuffix("\n") {
                                buffers[spec.jobID] = ""
                                if parts.last == "" { parts.removeLast() }
                            } else {
                                buffers[spec.jobID] = parts.popLast() ?? ""
                            }
                            return parts
                        }
                        for line in completedLines where !line.isEmpty {
                            onEvent(spec.jobID, EngineStreamEvent.parse(line: line))
                        }
                    }
                }
                if let exitURL = exitSnapshot[spec.jobID],
                   FileManager.default.fileExists(atPath: exitURL.path),
                   let raw = try? String(contentsOf: exitURL, encoding: .utf8),
                   let code = Int32(raw.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    // Flush any final unterminated line before marking finished
                    let trailing: String = partialBuffersLock.withLock { buffers in
                        let rem = buffers[spec.jobID] ?? ""
                        buffers[spec.jobID] = ""
                        return rem
                    }
                    if !trailing.isEmpty {
                        onEvent(spec.jobID, EngineStreamEvent.parse(line: trailing))
                    }
                    markFinishedOnce(spec.jobID, code)
                }
            }
        }

        let tailTask = Task.detached {
            while !Task.isCancelled {
                drainBatchLogs()
                try? await Task.sleep(for: .milliseconds(220))
            }
        }

        let batchCancelFlagPaths = launchSpecs.compactMap { jobCancelURLs[$0.jobID]?.path }

        func executeBatchAttempt(
            useZeroPrompt attemptZeroPrompt: Bool,
            password attemptPassword: String?
        ) async -> (exitCode: Int32, stderr: String) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
            let inPipe: Pipe?
            if attemptZeroPrompt {
                process.arguments = ZeroPromptAuthService.zeroPromptSudoArguments(
                    mode: "--runner-script",
                    arguments: [coordinatorURL.path]
                )
                process.standardInput = FileHandle.nullDevice
                inPipe = nil
            } else {
                process.arguments = AdminElevationPrompt.sudoArguments(forScriptPath: coordinatorURL.path)
                let p = Pipe()
                process.standardInput = p
                inPipe = p
            }
            let errPipe = Pipe()
            process.standardOutput = FileHandle.nullDevice
            process.standardError = errPipe
            batchProcesses[batchID] = process
            let errBox = OSAllocatedUnfairLock(initialState: Data())
            let errReadDone = DispatchGroup()

            return await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let resumed = OSAllocatedUnfairLock(initialState: false)
                    let resumeOnce: @Sendable (Int32, String) -> Void = { code, errText in
                        let shouldResume = resumed.withLock { already -> Bool in
                            if already { return false }
                            already = true
                            return true
                        }
                        if shouldResume {
                            continuation.resume(returning: (code, errText))
                        }
                    }

                    process.terminationHandler = { [weak self] proc in
                        _ = errReadDone.wait(timeout: .now() + 2.0)
                        let errData = errBox.withLock { $0 }
                        let errStr = String(data: errData, encoding: .utf8) ?? ""
                        Task {
                            await self?.clearBatchProcess(id: batchID, process: proc)
                        }
                        resumeOnce(proc.terminationStatus, errStr)
                    }

                    errReadDone.enter()
                    do {
                        try process.run()
                        if let inPipe, let pw = attemptPassword, let pwData = (pw + "\n").data(using: .utf8) {
                            try? inPipe.fileHandleForWriting.write(contentsOf: pwData)
                        }
                        try? inPipe?.fileHandleForWriting.close()
                        try? errPipe.fileHandleForWriting.close()
                        DispatchQueue.global(qos: .utility).async {
                            let data = (try? errPipe.fileHandleForReading.readToEnd()) ?? Data()
                            try? errPipe.fileHandleForReading.close()
                            errBox.withLock { $0 = data }
                            errReadDone.leave()
                        }
                    } catch {
                        try? inPipe?.fileHandleForWriting.close()
                        try? errPipe.fileHandleForWriting.close()
                        try? errPipe.fileHandleForReading.close()
                        errReadDone.leave()
                        self.clearBatchProcess(id: batchID, process: process)
                        resumeOnce(1, "Failed to launch privileged sudo batch: \(error.localizedDescription)")
                    }
                }
            } onCancel: {
                for flagPath in batchCancelFlagPaths {
                    FileManager.default.createFile(atPath: flagPath, contents: Data("1".utf8))
                }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5.5) {
                    if process.isRunning {
                        process.terminate()
                    }
                }
            }
        }

        var attempt = await executeBatchAttempt(useZeroPrompt: useZeroPrompt, password: adminPassword)

        // If Zero-Prompt runner rejects with exit 126 + ERROR: (e.g. outdated runner/whitelist/signature mismatch),
        // fall back cleanly to interactive TCC-preserving AdminElevationPrompt instead of failing dead.
        if useZeroPrompt && attempt.exitCode == 126 && attempt.stderr.contains("ERROR:") {
            let reasonSummary = attempt.stderr
                .components(separatedBy: .newlines)
                .first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
                ?? "Zero-Prompt runner rejected batch (exit 126)"
            for spec in launchSpecs {
                onEvent(spec.jobID, .warning("Zero-Prompt runner returned exit 126 (\(reasonSummary)) — falling back to direct administrator elevation."))
            }

            let fallbackPassword: String?
            if let existing = adminPassword {
                fallbackPassword = existing
            } else {
                fallbackPassword = await AdminElevationPrompt.requestValidatedAdminPassword(
                    reason: "Zero-Prompt runner fallback — authorize parallel macOS restore/imaging batch (\(launchSpecs.count) jobs).",
                    offerEnableZeroPrompt: false
                )
            }

            if let pw = fallbackPassword {
                attempt = await executeBatchAttempt(useZeroPrompt: false, password: pw)
            } else {
                tailTask.cancel()
                await tailTask.value
                drainBatchLogs()
                for spec in launchSpecs {
                    onEvent(spec.jobID, .warning("Administrator authorization cancelled by user."))
                    markFinishedOnce(spec.jobID, 128)
                }
                return
            }
        }

        let batchExit = attempt.exitCode
        if batchExit != 0 {
            let hasFileBytes = logSnapshot.values.contains { url in
                let sz = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.uint64Value ?? 0
                return sz > 0
            }
            let hadOutput = hasFileBytes || offsetsLock.withLock { dict in dict.values.contains(where: { $0 > 0 }) }
            if let event = Self.formatPrivilegedStderr(attempt.stderr, hadStreamOutput: hadOutput) {
                for spec in launchSpecs {
                    onEvent(spec.jobID, event)
                }
            }
        }

        try? await Task.sleep(for: .milliseconds(250))
        tailTask.cancel()
        await tailTask.value
        drainBatchLogs()

        for spec in launchSpecs {
            if let exitURL = jobExitURLs[spec.jobID],
               let raw = try? String(contentsOf: exitURL, encoding: .utf8),
               let code = Int32(raw.trimmingCharacters(in: .whitespacesAndNewlines)) {
                markFinishedOnce(spec.jobID, code)
            } else if let cancelURL = jobCancelURLs[spec.jobID],
                      FileManager.default.fileExists(atPath: cancelURL.path) {
                markFinishedOnce(spec.jobID, 143)
            } else {
                markFinishedOnce(spec.jobID, max(batchExit, 1))
            }
        }
    }

    func runUnprivileged(
        jobID: UUID = UUID(),
        executable: String,
        arguments: [String],
        onEvent: @escaping @Sendable (EngineStreamEvent) -> Void
    ) async -> Int32 {
        if consumePendingCancelled(jobID) || Task.isCancelled {
            onEvent(.warning("Operation cancelled before launch."))
            return 143
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice

        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/usr/sbin:/usr/bin:/sbin:/bin"
        process.environment = env

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        activeProcesses[jobID] = process

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let readHandle = pipe.fileHandleForReading
                let writeHandle = pipe.fileHandleForWriting
                let buffer = OSAllocatedUnfairLock(initialState: Data())
                let terminatedDeadline = OSAllocatedUnfairLock(initialState: Date?.none)
                let resumed = OSAllocatedUnfairLock(initialState: false)
                let drainDone = DispatchSemaphore(value: 0)
                let drainQueue = DispatchQueue(label: "com.yesrestorebackup.cmd.drain.\(jobID.uuidString)", qos: .utility)

                let resumeOnce: @Sendable (Int32) -> Void = { code in
                    let shouldResume = resumed.withLock { already -> Bool in
                        if already { return false }
                        already = true
                        return true
                    }
                    if shouldResume {
                        continuation.resume(returning: code)
                    }
                }

                let consumeChunk: @Sendable (Data) -> Void = { chunk in
                    guard !chunk.isEmpty else { return }
                    let lines: [String] = buffer.withLock { data in
                        data.append(chunk)
                        var extracted: [String] = []
                        while let newlineRange = data.firstRange(of: Data([0x0A])) {
                            let lineData = data.subdata(in: 0..<newlineRange.lowerBound)
                            data.removeSubrange(0..<newlineRange.upperBound)
                            let text = String(decoding: lineData, as: UTF8.self)
                                .trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
                            if !text.isEmpty {
                                extracted.append(text)
                            }
                        }
                        return extracted
                    }
                    for text in lines {
                        onEvent(EngineStreamEvent.parse(line: text))
                    }
                }

                process.terminationHandler = { [weak self] proc in
                    // Signal the single reader thread to finish draining within a bounded window
                    // so inherited grandchild FDs can never deadlock terminationHandler and the
                    // FileHandle is NEVER closed from another thread while reading.
                    terminatedDeadline.withLock { $0 = Date().addingTimeInterval(1.5) }
                    _ = drainDone.wait(timeout: .now() + 2.5)

                    let trailing: String? = buffer.withLock { data in
                        guard !data.isEmpty else { return nil }
                        let text = String(decoding: data, as: UTF8.self)
                            .trimmingCharacters(in: .newlines)
                        data.removeAll()
                        return text
                    }
                    if let trailing, !trailing.isEmpty {
                        onEvent(EngineStreamEvent.parse(line: trailing))
                    }

                    Task {
                        await self?.clearProcess(id: jobID, process: proc)
                    }
                    resumeOnce(proc.terminationStatus)
                }

                do {
                    try process.run()
                    try? writeHandle.close()

                    let fd = readHandle.fileDescriptor
                    drainQueue.async {
                        defer {
                            try? readHandle.close()
                            drainDone.signal()
                        }
                        var readBuf = [UInt8](repeating: 0, count: 4096)
                        while true {
                            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                            let pr = Darwin.poll(&pfd, 1, 100)
                            if pr > 0 {
                                let n = Darwin.read(fd, &readBuf, readBuf.count)
                                if n > 0 {
                                    consumeChunk(Data(bytes: readBuf, count: n))
                                } else {
                                    break
                                }
                            } else if pr == 0 {
                                if let deadline = terminatedDeadline.withLock({ $0 }), Date() >= deadline {
                                    break
                                }
                            } else {
                                if errno == EINTR { continue }
                                break
                            }
                        }
                    }

                    if Task.isCancelled && process.isRunning {
                        Self.terminateProcessTree(process)
                    }
                } catch {
                    try? writeHandle.close()
                    try? readHandle.close()
                    onEvent(.error("Failed to launch process: \(error.localizedDescription)"))
                    self.clearProcess(id: jobID, process: process)
                    resumeOnce(1)
                }
            }
        } onCancel: {
            if process.isRunning {
                Self.terminateProcessTree(process)
            }
        }
    }

    /// Runs a command with direct TCC-preserving `sudo` elevation (zero-prompt when One-Time Access is enabled,
    /// otherwise direct `-k -S` password prompt), streaming live output from a private temporary log file (`0700`).
    private func runPrivileged(
        jobID: UUID,
        scriptPath: String,
        arguments: [String],
        onEvent: @escaping @Sendable (EngineStreamEvent) -> Void
    ) async -> Int32 {
        if consumePendingCancelled(jobID) || Task.isCancelled {
            onEvent(.warning("Operation cancelled before launch."))
            return 143
        }

        let fdaProceed = await AdminElevationPrompt.confirmFullDiskAccessIfNeeded()
        guard fdaProceed else {
            onEvent(.warning("Operation paused — enable Full Disk Access for Yes Restore & Backup in System Settings and relaunch the app."))
            return 126
        }

        let (zpActive, bundleIssue) = await Task.detached(priority: .userInitiated) {
            let active = ZeroPromptAuthService.isActive()
            let issue = ZeroPromptAuthService.currentBundleCompatibilityIssue()
            return (active, issue)
        }.value

        var useZeroPrompt = zpActive && (bundleIssue == nil)
        if zpActive, let bundleIssue {
            onEvent(.info("Skipping Zero-Prompt runner (\(bundleIssue)) — using direct TCC-preserving administrator elevation."))
        }

        var adminPassword: String? = nil
        if !useZeroPrompt {
            let cmdSummary = arguments.first.map { "macdeploy \($0)" } ?? "privileged disk operation"
            guard let pw = await AdminElevationPrompt.requestValidatedAdminPassword(
                reason: "Authorize \(cmdSummary) on this Mac.",
                offerEnableZeroPrompt: bundleIssue == nil
            ) else {
                onEvent(.warning("Administrator authorization cancelled by user."))
                return 128
            }
            adminPassword = pw
            if bundleIssue == nil {
                useZeroPrompt = await Task.detached(priority: .userInitiated) {
                    ZeroPromptAuthService.isActive() && ZeroPromptAuthService.currentBundleCompatibilityIssue() == nil
                }.value
            }
        }

        if consumePendingCancelled(jobID) || Task.isCancelled {
            onEvent(.warning("Operation cancelled before launch."))
            return 143
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("YesRestoreBackup-\(jobID.uuidString)", isDirectory: true)
        let runnerURL = tempDir.appendingPathComponent("runner.sh")
        let logURL = tempDir.appendingPathComponent("stream.log")
        let cancelURL = tempDir.appendingPathComponent("cancel.flag")

        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tempDir.path)
            FileManager.default.createFile(atPath: logURL.path, contents: nil, attributes: [.posixPermissions: 0o600])

            let quotedArgs = ([scriptPath] + arguments).map { Self.shellQuote($0) }.joined(separator: " ")
            let qCancel = Self.shellQuote(cancelURL.path)
            let runnerBody = """
            #!/bin/zsh -f
            \(ZeroPromptAuthService.whitelistedScriptHeader)
            export PATH="/usr/sbin:/usr/bin:/sbin:/bin"
            exec >> \(Self.shellQuote(logURL.path)) 2>&1
            kill_tree() {
              local target_pid="$1" sig="${2:-TERM}"
              local child
              for child in $(/usr/bin/pgrep -P "$target_pid" 2>/dev/null || true); do
                kill_tree "$child" "$sig"
              done
              /bin/kill -"$sig" "$target_pid" 2>/dev/null || true
            }
            /bin/zsh -f \(quotedArgs) &
            child_pid=$!
            trap 'kill_tree "$child_pid" TERM' INT TERM
            cancel_ticks=0
            while /bin/kill -0 "$child_pid" 2>/dev/null; do
              if [[ -f \(qCancel) ]]; then
                if (( cancel_ticks == 0 )); then
                  kill_tree "$child_pid" TERM
                elif (( cancel_ticks >= 17 )); then
                  kill_tree "$child_pid" KILL
                fi
                cancel_ticks=$(( cancel_ticks + 1 ))
              fi
              /bin/sleep 0.30
            done
            wait "$child_pid"
            exit $?
            """
            try runnerBody.write(to: runnerURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: runnerURL.path)
            singleCancelFlags[jobID] = cancelURL
        } catch {
            try? FileManager.default.removeItem(at: tempDir)
            onEvent(.error("Failed to prepare privileged runner: \(error.localizedDescription)"))
            return 1
        }

        defer {
            singleCancelFlags.removeValue(forKey: jobID)
            try? FileManager.default.removeItem(at: tempDir)
        }

        struct SingleDrainState {
            var offset: UInt64 = 0
            var pendingBuffer: Data = Data()
        }
        let drainLock = OSAllocatedUnfairLock(initialState: SingleDrainState())

        let drainLog: @Sendable (Bool) -> Void = { flushRemaining in
            let pendingEvents: [EngineStreamEvent] = drainLock.withLock { state in
                var events: [EngineStreamEvent] = []
                if let handle = try? FileHandle(forReadingFrom: logURL) {
                    try? handle.seek(toOffset: state.offset)
                    let data = handle.readDataToEndOfFile()
                    try? handle.close()
                    if !data.isEmpty {
                        state.offset += UInt64(data.count)
                        state.pendingBuffer.append(data)
                        while let nlRange = state.pendingBuffer.firstRange(of: Data([0x0A])) {
                            let lineData = state.pendingBuffer.subdata(in: 0..<nlRange.lowerBound)
                            state.pendingBuffer.removeSubrange(0..<nlRange.upperBound)
                            let text = String(decoding: lineData, as: UTF8.self)
                                .trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
                            if !text.isEmpty {
                                events.append(EngineStreamEvent.parse(line: text))
                            }
                        }
                    }
                }
                if flushRemaining && !state.pendingBuffer.isEmpty {
                    let rem = state.pendingBuffer
                    state.pendingBuffer = Data()
                    let text = String(decoding: rem, as: UTF8.self)
                        .trimmingCharacters(in: .newlines)
                    if !text.isEmpty {
                        events.append(EngineStreamEvent.parse(line: text))
                    }
                }
                return events
            }
            for event in pendingEvents {
                onEvent(event)
            }
        }

        let tailTask = Task.detached {
            while !Task.isCancelled {
                drainLog(false)
                try? await Task.sleep(for: .milliseconds(250))
            }
        }

        let cancelFlagPath = cancelURL.path

        func executeSingleAttempt(
            useZeroPrompt attemptZeroPrompt: Bool,
            password attemptPassword: String?
        ) async -> (exitCode: Int32, stderr: String) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
            let inPipe: Pipe?
            if attemptZeroPrompt {
                process.arguments = ZeroPromptAuthService.zeroPromptSudoArguments(
                    mode: "--runner-script",
                    arguments: [runnerURL.path]
                )
                process.standardInput = FileHandle.nullDevice
                inPipe = nil
            } else {
                process.arguments = AdminElevationPrompt.sudoArguments(forScriptPath: runnerURL.path)
                let p = Pipe()
                process.standardInput = p
                inPipe = p
            }
            let errPipe = Pipe()
            process.standardOutput = FileHandle.nullDevice
            process.standardError = errPipe
            activeProcesses[jobID] = process

            return await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let resumed = OSAllocatedUnfairLock(initialState: false)
                    let errBox = OSAllocatedUnfairLock(initialState: Data())
                    let errReadDone = DispatchGroup()
                    let resumeOnce: @Sendable (Int32, String) -> Void = { code, errText in
                        let shouldResume = resumed.withLock { already -> Bool in
                            if already { return false }
                            already = true
                            return true
                        }
                        if shouldResume {
                            continuation.resume(returning: (code, errText))
                        }
                    }

                    process.terminationHandler = { [weak self] proc in
                        _ = errReadDone.wait(timeout: .now() + 2.0)
                        let errData = errBox.withLock { $0 }
                        let errStr = String(data: errData, encoding: .utf8) ?? ""
                        Task {
                            await self?.clearProcess(id: jobID, process: proc)
                        }
                        resumeOnce(proc.terminationStatus, errStr)
                    }
                    errReadDone.enter()
                    do {
                        try process.run()
                        if let inPipe, let pw = attemptPassword, let pwData = (pw + "\n").data(using: .utf8) {
                            try? inPipe.fileHandleForWriting.write(contentsOf: pwData)
                        }
                        try? inPipe?.fileHandleForWriting.close()
                        try? errPipe.fileHandleForWriting.close()
                        DispatchQueue.global(qos: .utility).async {
                            let data = (try? errPipe.fileHandleForReading.readToEnd()) ?? Data()
                            try? errPipe.fileHandleForReading.close()
                            errBox.withLock { $0 = data }
                            errReadDone.leave()
                        }
                    } catch {
                        try? inPipe?.fileHandleForWriting.close()
                        try? errPipe.fileHandleForWriting.close()
                        try? errPipe.fileHandleForReading.close()
                        errReadDone.leave()
                        self.clearProcess(id: jobID, process: process)
                        resumeOnce(1, "Failed to launch privileged sudo runner: \(error.localizedDescription)")
                    }
                }
            } onCancel: {
                FileManager.default.createFile(atPath: cancelFlagPath, contents: Data("1".utf8))
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5.5) {
                    if process.isRunning {
                        process.terminate()
                    }
                }
            }
        }

        var attempt = await executeSingleAttempt(useZeroPrompt: useZeroPrompt, password: adminPassword)

        // If Zero-Prompt runner rejects with exit 126 + ERROR: (whitelist/signature/runner mismatch),
        // fall back cleanly to interactive TCC-preserving AdminElevationPrompt instead of failing dead.
        if useZeroPrompt && attempt.exitCode == 126 && attempt.stderr.contains("ERROR:") {
            let reasonSummary = attempt.stderr
                .components(separatedBy: .newlines)
                .first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
                ?? "Zero-Prompt runner rejected request (exit 126)"
            onEvent(.warning("Zero-Prompt runner returned exit 126 (\(reasonSummary)) — falling back to direct administrator elevation."))

            let fallbackPassword: String?
            if let existing = adminPassword {
                fallbackPassword = existing
            } else {
                let cmdSummary = arguments.first.map { "macdeploy \($0)" } ?? "privileged disk operation"
                fallbackPassword = await AdminElevationPrompt.requestValidatedAdminPassword(
                    reason: "Zero-Prompt runner fallback — authorize \(cmdSummary) on this Mac.",
                    offerEnableZeroPrompt: false
                )
            }

            guard let pw = fallbackPassword else {
                onEvent(.warning("Administrator authorization cancelled by user."))
                tailTask.cancel()
                await tailTask.value
                drainLog(true)
                return 128
            }
            attempt = await executeSingleAttempt(useZeroPrompt: false, password: pw)
        }

        if attempt.exitCode != 0 {
            let fileSize = (try? FileManager.default.attributesOfItem(atPath: logURL.path)[.size] as? NSNumber)?.uint64Value ?? 0
            let hadOutput = fileSize > 0 || drainLock.withLock { $0.offset > 0 }
            if let event = Self.formatPrivilegedStderr(attempt.stderr, hadStreamOutput: hadOutput) {
                onEvent(event)
            }
        }

        tailTask.cancel()
        await tailTask.value
        drainLog(true)
        return attempt.exitCode
    }

    /// Filters raw privileged runner (`sudo` / `osascript`) stderr so user cancellations produce clean
    /// warnings and redundant wrappers do not duplicate already-streamed engine logs.
    nonisolated static func formatPrivilegedStderr(_ raw: String, hadStreamOutput: Bool) -> EngineStreamEvent? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("(-128)") || trimmed.localizedCaseInsensitiveContains("User canceled") {
            return .warning("Administrator authorization cancelled by user.")
        }
        if hadStreamOutput && trimmed.localizedCaseInsensitiveContains("execution error:") {
            return nil
        }
        return .error(trimmed)
    }

    private func clearProcess(id: UUID, process: Process) {
        if activeProcesses[id] === process {
            activeProcesses.removeValue(forKey: id)
        }
    }

    private func clearBatchProcess(id: UUID, process: Process) {
        if batchProcesses[id] === process {
            batchProcesses.removeValue(forKey: id)
        }
    }

    nonisolated static func shellQuote(_ value: String) -> String {
        let sanitized = ZeroPromptAuthService.sanitizeScriptArgument(value)
        return "'" + sanitized.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    nonisolated static func appleScriptStringLiteral(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}
