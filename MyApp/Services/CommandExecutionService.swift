//
//  CommandExecutionService.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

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

/// Executes the bundled `macdeploy.sh` engine with live streaming output, supporting both
/// single jobs and single-prompt multi-Mac parallel batches with portable macOS admin elevation.
actor CommandExecutionService {
    private var activeProcesses: [UUID: Process] = [:]
    private var batchCancelFlags: [UUID: URL] = [:]
    private var batchProcesses: [UUID: Process] = [:]

    func cancelJob(id: UUID) {
        if let flagURL = batchCancelFlags[id] {
            FileManager.default.createFile(atPath: flagURL.path, contents: Data("1".utf8))
            batchCancelFlags.removeValue(forKey: id)
            return
        }
        if let proc = activeProcesses[id], proc.isRunning {
            proc.terminate()
        }
        activeProcesses.removeValue(forKey: id)
    }

    func cancelAllProcesses() {
        for (_, flagURL) in batchCancelFlags {
            FileManager.default.createFile(atPath: flagURL.path, contents: Data("1".utf8))
        }
        batchCancelFlags.removeAll()
        for (_, proc) in activeProcesses where proc.isRunning {
            proc.terminate()
        }
        activeProcesses.removeAll()
        for (_, proc) in batchProcesses where proc.isRunning {
            proc.terminate()
        }
        batchProcesses.removeAll()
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
        guard let scriptURL = Bundle.main.url(forResource: "macdeploy", withExtension: "sh") else {
            onEvent(.error("Bundled macdeploy.sh engine not found inside app resources."))
            return 127
        }

        if requiresAdmin {
            return await runPrivileged(jobID: jobID, scriptPath: scriptURL.path, arguments: arguments, onEvent: onEvent)
        } else {
            // Pass `-f` (--no-rcs) so user shell dotfiles (~/.zshenv) cannot interfere with or stall execution
            return await runUnprivileged(
                jobID: jobID,
                executable: "/bin/zsh",
                arguments: ["-f", scriptURL.path] + arguments,
                onEvent: onEvent
            )
        }
    }

    /// Runs multiple `macdeploy.sh` jobs concurrently. When `requiresAdmin == true` and more than 1 job
    /// is queued, launches all jobs inside ONE single macOS Administrator password prompt, streaming
    /// isolated per-job logs and supporting individual per-job cancellation.
    func runBundledEngineBatch(
        specs: [EngineBatchJobSpec],
        requiresAdmin: Bool,
        onEvent: @escaping @Sendable (UUID, EngineStreamEvent) -> Void,
        onJobFinished: @escaping @Sendable (UUID, Int32) -> Void
    ) async {
        guard !specs.isEmpty else { return }

        if specs.count == 1, let only = specs.first {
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
            for spec in specs {
                onEvent(spec.jobID, .error("Bundled macdeploy.sh engine not found inside app resources."))
                onJobFinished(spec.jobID, 127)
            }
            return
        }

        if !requiresAdmin {
            await withTaskGroup(of: Void.self) { group in
                for spec in specs {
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

        // Single-prompt privileged parallel batch coordinator
        let batchID = UUID()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("YesRestoreBatch-\(batchID.uuidString)", isDirectory: true)
        let coordinatorURL = tempDir.appendingPathComponent("batch_runner.sh")

        var jobLogURLs: [UUID: URL] = [:]
        var jobExitURLs: [UUID: URL] = [:]
        var scriptLines: [String] = [
            "#!/bin/zsh -f",
            "export PATH=\"/usr/sbin:/usr/bin:/sbin:/bin\"",
            "typeset -A CHILD_PIDS",
            "typeset -A CANCEL_FLAGS",
            "cleanup_children() {",
            "  for k in ${(k)CHILD_PIDS}; do",
            "    kill -TERM \"${CHILD_PIDS[$k]}\" 2>/dev/null || true",
            "  done",
            "}",
            "trap cleanup_children INT TERM"
        ]

        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tempDir.path)

            for (index, spec) in specs.enumerated() {
                let key = "job_\(index)"
                let logURL = tempDir.appendingPathComponent("stream_\(spec.jobID.uuidString).log")
                let exitURL = tempDir.appendingPathComponent("exit_\(spec.jobID.uuidString).code")
                let cancelURL = tempDir.appendingPathComponent("cancel_\(spec.jobID.uuidString).flag")
                FileManager.default.createFile(atPath: logURL.path, contents: nil, attributes: [.posixPermissions: 0o600])

                jobLogURLs[spec.jobID] = logURL
                jobExitURLs[spec.jobID] = exitURL
                batchCancelFlags[spec.jobID] = cancelURL

                let quotedArgs = ([scriptURL.path] + spec.arguments).map { Self.shellQuote($0) }.joined(separator: " ")
                let qLog = Self.shellQuote(logURL.path)
                let qExit = Self.shellQuote(exitURL.path)
                let qCancel = Self.shellQuote(cancelURL.path)

                scriptLines.append("(")
                scriptLines.append("  /bin/zsh -f \(quotedArgs) >> \(qLog) 2>&1")
                scriptLines.append("  rc=$?")
                scriptLines.append("  echo \"$rc\" > \(qExit)")
                scriptLines.append(") &")
                scriptLines.append("CHILD_PIDS[\(key)]=$!")
                scriptLines.append("CANCEL_FLAGS[\(key)]=\(qCancel)")
            }

            // Poll for individual per-job cancellation flags while waiting for all children to finish
            scriptLines.append("""
            while true; do
              alive=0
              for k in ${(k)CHILD_PIDS}; do
                pid="${CHILD_PIDS[$k]}"
                if kill -0 "$pid" 2>/dev/null; then
                  alive=1
                  if [[ -f "${CANCEL_FLAGS[$k]}" ]]; then
                    pkill -TERM -P "$pid" 2>/dev/null || true
                    kill -TERM "$pid" 2>/dev/null || true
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
            for spec in specs {
                batchCancelFlags.removeValue(forKey: spec.jobID)
                onEvent(spec.jobID, .error("Failed to prepare privileged batch runner: \(error.localizedDescription)"))
                onJobFinished(spec.jobID, 1)
            }
            try? FileManager.default.removeItem(at: tempDir)
            return
        }

        defer {
            for spec in specs {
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
        let offsetsLock = OSAllocatedUnfairLock(initialState: [UUID: UInt64]())

        let drainBatchLogs: @Sendable () -> Void = {
            for spec in specs {
                if let logURL = logSnapshot[spec.jobID],
                   let handle = try? FileHandle(forReadingFrom: logURL) {
                    let off = offsetsLock.withLock { $0[spec.jobID] ?? 0 }
                    try? handle.seek(toOffset: off)
                    let data = handle.readDataToEndOfFile()
                    try? handle.close()
                    if !data.isEmpty {
                        offsetsLock.withLock { $0[spec.jobID] = off + UInt64(data.count) }
                        if let chunk = String(data: data, encoding: .utf8) {
                            for line in chunk.components(separatedBy: .newlines) where !line.isEmpty {
                                onEvent(spec.jobID, EngineStreamEvent.parse(line: line))
                            }
                        }
                    }
                }
                if let exitURL = exitSnapshot[spec.jobID],
                   FileManager.default.fileExists(atPath: exitURL.path),
                   let raw = try? String(contentsOf: exitURL, encoding: .utf8) {
                    let code = Int32(raw.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 1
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

        let appleScript = "do shell script \(Self.appleScriptStringLiteral(coordinatorURL.path)) with administrator privileges"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", appleScript]
        process.standardInput = FileHandle.nullDevice
        let errPipe = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errPipe
        batchProcesses[batchID] = process

        let batchExit: Int32 = await withCheckedContinuation { continuation in
            let resumed = OSAllocatedUnfairLock(initialState: false)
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

            process.terminationHandler = { [weak self] proc in
                let errData = (try? errPipe.fileHandleForReading.readToEnd()) ?? Data()
                try? errPipe.fileHandleForReading.close()
                if proc.terminationStatus != 0,
                   let errStr = String(data: errData, encoding: .utf8) {
                    let hasFileBytes = logSnapshot.values.contains { url in
                        let sz = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.uint64Value ?? 0
                        return sz > 0
                    }
                    let hadOutput = hasFileBytes || offsetsLock.withLock { dict in dict.values.contains(where: { $0 > 0 }) }
                    if let event = Self.formatPrivilegedStderr(errStr, hadStreamOutput: hadOutput) {
                        for spec in specs {
                            onEvent(spec.jobID, event)
                        }
                    }
                }
                Task {
                    await self?.clearBatchProcess(id: batchID)
                }
                resumeOnce(proc.terminationStatus)
            }

            do {
                try process.run()
                try? errPipe.fileHandleForWriting.close()
            } catch {
                try? errPipe.fileHandleForWriting.close()
                try? errPipe.fileHandleForReading.close()
                for spec in specs {
                    onEvent(spec.jobID, .error("Failed to launch administrator prompt: \(error.localizedDescription)"))
                }
                self.clearBatchProcess(id: batchID)
                resumeOnce(1)
            }
        }

        try? await Task.sleep(for: .milliseconds(250))
        tailTask.cancel()
        drainBatchLogs()

        // Drain any remaining unnotified jobs (e.g., if user clicked Cancel on macOS Admin prompt)
        for spec in specs {
            if let exitURL = jobExitURLs[spec.jobID],
               let raw = try? String(contentsOf: exitURL, encoding: .utf8),
               let code = Int32(raw.trimmingCharacters(in: .whitespacesAndNewlines)) {
                markFinishedOnce(spec.jobID, code)
            } else {
                markFinishedOnce(spec.jobID, batchExit == 0 ? 0 : max(batchExit, 1))
            }
        }
    }

    func runUnprivileged(
        jobID: UUID = UUID(),
        executable: String,
        arguments: [String],
        onEvent: @escaping @Sendable (EngineStreamEvent) -> Void
    ) async -> Int32 {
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

        return await withCheckedContinuation { continuation in
            let readHandle = pipe.fileHandleForReading
            let writeHandle = pipe.fileHandleForWriting
            let buffer = OSAllocatedUnfairLock(initialState: Data())
            let resumed = OSAllocatedUnfairLock(initialState: false)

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
                        if let text = String(data: lineData, encoding: .utf8), !text.isEmpty {
                            extracted.append(text)
                        }
                    }
                    return extracted
                }
                for text in lines {
                    onEvent(EngineStreamEvent.parse(line: text))
                }
            }

            readHandle.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                    return
                }
                consumeChunk(chunk)
            }

            process.terminationHandler = { [weak self] proc in
                readHandle.readabilityHandler = nil
                if let remaining = try? readHandle.readToEnd(), !remaining.isEmpty {
                    consumeChunk(remaining)
                }
                try? readHandle.close()

                let trailing: String? = buffer.withLock { data in
                    guard !data.isEmpty else { return nil }
                    let text = String(data: data, encoding: .utf8)
                    data.removeAll()
                    return text
                }
                if let trailing, !trailing.isEmpty {
                    onEvent(EngineStreamEvent.parse(line: trailing))
                }

                Task {
                    await self?.clearProcess(id: jobID)
                }
                resumeOnce(proc.terminationStatus)
            }

            do {
                try process.run()
                try? writeHandle.close()
            } catch {
                readHandle.readabilityHandler = nil
                try? writeHandle.close()
                try? readHandle.close()
                onEvent(.error("Failed to launch process: \(error.localizedDescription)"))
                self.clearProcess(id: jobID)
                resumeOnce(1)
            }
        }
    }

    /// Runs a command with native macOS admin authentication (`osascript`), streaming live
    /// output from a private temporary log file (`0700`) without requiring permanent helper daemons.
    private func runPrivileged(
        jobID: UUID,
        scriptPath: String,
        arguments: [String],
        onEvent: @escaping @Sendable (EngineStreamEvent) -> Void
    ) async -> Int32 {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("YesRestoreBackup-\(jobID.uuidString)", isDirectory: true)
        let runnerURL = tempDir.appendingPathComponent("runner.sh")
        let logURL = tempDir.appendingPathComponent("stream.log")

        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tempDir.path)
            FileManager.default.createFile(atPath: logURL.path, contents: nil, attributes: [.posixPermissions: 0o600])

            let quotedArgs = ([scriptPath] + arguments).map { Self.shellQuote($0) }.joined(separator: " ")
            // Redirect strictly to stream.log (NOT tee) so osascript never captures and re-dumps the full log on non-zero exit
            let runnerBody = """
            #!/bin/zsh -f
            export PATH="/usr/sbin:/usr/bin:/sbin:/bin"
            exec >> \(Self.shellQuote(logURL.path)) 2>&1
            /bin/zsh -f \(quotedArgs)
            """
            try runnerBody.write(to: runnerURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: runnerURL.path)
        } catch {
            onEvent(.error("Failed to prepare privileged runner: \(error.localizedDescription)"))
            return 1
        }

        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }

        let offsetLock = OSAllocatedUnfairLock(initialState: UInt64(0))
        let drainLog: @Sendable () -> Void = {
            if let handle = try? FileHandle(forReadingFrom: logURL) {
                let off = offsetLock.withLock { $0 }
                try? handle.seek(toOffset: off)
                let data = handle.readDataToEndOfFile()
                try? handle.close()
                if !data.isEmpty {
                    offsetLock.withLock { $0 = off + UInt64(data.count) }
                    if let chunk = String(data: data, encoding: .utf8) {
                        for line in chunk.components(separatedBy: .newlines) where !line.isEmpty {
                            onEvent(EngineStreamEvent.parse(line: line))
                        }
                    }
                }
            }
        }

        let tailTask = Task.detached {
            while !Task.isCancelled {
                drainLog()
                try? await Task.sleep(for: .milliseconds(250))
            }
        }

        let appleScript = "do shell script \(Self.appleScriptStringLiteral(runnerURL.path)) with administrator privileges"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", appleScript]
        process.standardInput = FileHandle.nullDevice
        let errPipe = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errPipe
        activeProcesses[jobID] = process

        let exitCode: Int32 = await withCheckedContinuation { continuation in
            let resumed = OSAllocatedUnfairLock(initialState: false)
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

            process.terminationHandler = { [weak self] proc in
                let errData = (try? errPipe.fileHandleForReading.readToEnd()) ?? Data()
                try? errPipe.fileHandleForReading.close()
                if proc.terminationStatus != 0,
                   let errStr = String(data: errData, encoding: .utf8) {
                    let fileSize = (try? FileManager.default.attributesOfItem(atPath: logURL.path)[.size] as? NSNumber)?.uint64Value ?? 0
                    let hadOutput = fileSize > 0 || offsetLock.withLock { $0 > 0 }
                    if let event = Self.formatPrivilegedStderr(errStr, hadStreamOutput: hadOutput) {
                        onEvent(event)
                    }
                }
                Task {
                    await self?.clearProcess(id: jobID)
                }
                resumeOnce(proc.terminationStatus)
            }
            do {
                try process.run()
                try? errPipe.fileHandleForWriting.close()
            } catch {
                try? errPipe.fileHandleForWriting.close()
                try? errPipe.fileHandleForReading.close()
                onEvent(.error("Failed to launch administrator prompt: \(error.localizedDescription)"))
                self.clearProcess(id: jobID)
                resumeOnce(1)
            }
        }

        try? await Task.sleep(for: .milliseconds(250))
        tailTask.cancel()
        drainLog()
        return exitCode
    }

    /// Filters raw `osascript` stderr so user cancellations produce clean warnings and
    /// redundant AppleScript `execution error:` wrappers do not duplicate already-streamed logs.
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

    private func clearProcess(id: UUID) {
        activeProcesses.removeValue(forKey: id)
    }

    private func clearBatchProcess(id: UUID) {
        batchProcesses.removeValue(forKey: id)
    }

    nonisolated static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    nonisolated static func appleScriptStringLiteral(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}
