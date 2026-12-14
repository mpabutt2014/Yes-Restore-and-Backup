//
//  CommandExecutionService.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import Foundation
import os

nonisolated enum EngineStreamEvent: Sendable {
    case step(phase: String, message: String)
    case progress(percent: Double, message: String)
    case info(String)
    case warning(String)
    case error(String)
    case done(String)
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
        return .rawLine(trimmed)
    }
}

/// Executes the bundled `macdeploy.sh` engine with live streaming output, supporting both
/// unprivileged commands and portable macOS administrator elevation via `osascript`.
actor CommandExecutionService {
    private var activeProcess: Process?
    private var activeLogFileURL: URL?

    func cancelActiveProcess() {
        activeProcess?.terminate()
        activeProcess = nil
    }

    /// Runs the bundled `macdeploy.sh` script with optional administrator elevation.
    func runBundledEngine(
        arguments: [String],
        requiresAdmin: Bool,
        onEvent: @escaping @Sendable (EngineStreamEvent) -> Void
    ) async -> Int32 {
        guard let scriptURL = Bundle.main.url(forResource: "macdeploy", withExtension: "sh") else {
            onEvent(.error("Bundled macdeploy.sh engine not found inside app resources."))
            return 127
        }

        if requiresAdmin {
            return await runPrivileged(scriptPath: scriptURL.path, arguments: arguments, onEvent: onEvent)
        } else {
            return await runUnprivileged(executable: "/bin/zsh", arguments: [scriptURL.path] + arguments, onEvent: onEvent)
        }
    }

    func runUnprivileged(
        executable: String,
        arguments: [String],
        onEvent: @escaping @Sendable (EngineStreamEvent) -> Void
    ) async -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        activeProcess = process

        return await withCheckedContinuation { continuation in
            let readHandle = pipe.fileHandleForReading
            let buffer = OSAllocatedUnfairLock(initialState: Data())

            readHandle.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    readHandle.readabilityHandler = nil
                    return
                }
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

            process.terminationHandler = { [weak self] proc in
                readHandle.readabilityHandler = nil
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
                    await self?.clearActiveProcess()
                }
                continuation.resume(returning: proc.terminationStatus)
            }

            do {
                try process.run()
            } catch {
                onEvent(.error("Failed to launch process: \(error.localizedDescription)"))
                activeProcess = nil
                continuation.resume(returning: 1)
            }
        }
    }

    /// Runs a command with native macOS admin authentication (`osascript`), streaming live
    /// output from a private temporary log file (`0700`) without requiring permanent helper daemons.
    private func runPrivileged(
        scriptPath: String,
        arguments: [String],
        onEvent: @escaping @Sendable (EngineStreamEvent) -> Void
    ) async -> Int32 {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("YesRestoreBackup-\(UUID().uuidString)", isDirectory: true)
        let runnerURL = tempDir.appendingPathComponent("runner.sh")
        let logURL = tempDir.appendingPathComponent("stream.log")

        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tempDir.path)
            FileManager.default.createFile(atPath: logURL.path, contents: nil, attributes: [.posixPermissions: 0o600])

            let quotedArgs = ([scriptPath] + arguments).map { Self.shellQuote($0) }.joined(separator: " ")
            let runnerBody = """
            #!/bin/zsh
            exec > >(tee -a \(Self.shellQuote(logURL.path))) 2>&1
            /bin/zsh \(quotedArgs)
            """
            try runnerBody.write(to: runnerURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: runnerURL.path)
        } catch {
            onEvent(.error("Failed to prepare privileged runner: \(error.localizedDescription)"))
            return 1
        }

        activeLogFileURL = logURL
        defer {
            try? FileManager.default.removeItem(at: tempDir)
            activeLogFileURL = nil
        }

        // Background log tailer streaming live lines into SwiftUI while osascript runs
        let tailTask = Task.detached {
            var offset: UInt64 = 0
            while !Task.isCancelled {
                if let handle = try? FileHandle(forReadingFrom: logURL) {
                    try? handle.seek(toOffset: offset)
                    let data = handle.readDataToEndOfFile()
                    offset += UInt64(data.count)
                    try? handle.close()
                    if !data.isEmpty, let chunk = String(data: data, encoding: .utf8) {
                        for line in chunk.components(separatedBy: .newlines) where !line.isEmpty {
                            onEvent(EngineStreamEvent.parse(line: line))
                        }
                    }
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }

        let appleScript = "do shell script \(Self.appleScriptStringLiteral(runnerURL.path)) with administrator privileges"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", appleScript]
        let errPipe = Pipe()
        process.standardOutput = Pipe()
        process.standardError = errPipe
        activeProcess = process

        let exitCode: Int32 = await withCheckedContinuation { continuation in
            process.terminationHandler = { [weak self] proc in
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                if proc.terminationStatus != 0,
                   let errStr = String(data: errData, encoding: .utf8),
                   !errStr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    onEvent(.error(errStr.trimmingCharacters(in: .whitespacesAndNewlines)))
                }
                Task {
                    await self?.clearActiveProcess()
                }
                continuation.resume(returning: proc.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                onEvent(.error("Failed to launch administrator prompt: \(error.localizedDescription)"))
                continuation.resume(returning: 1)
            }
        }

        // Give the tailer one final sweep before cancelling
        try? await Task.sleep(for: .milliseconds(350))
        tailTask.cancel()
        return exitCode
    }

    private func clearActiveProcess() {
        activeProcess = nil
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
