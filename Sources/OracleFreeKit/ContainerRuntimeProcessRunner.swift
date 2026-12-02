import Darwin
import Foundation

struct ContainerRuntimeCommandResult: Equatable, Sendable {
    enum Termination: Equatable, Sendable {
        case exited(Int32)
        case signaled(Int32)
        case timedOut(UInt64)
        case launchFailed(String)
    }

    let stdout: Data
    let stderr: Data
    let termination: Termination

    func failure(runtimeName: String, operation: ContainerRuntimeOperation) -> ContainerRuntimeCommandFailure {
        let output = String(decoding: stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let error = String(decoding: stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let diagnostic: String
        let message: String
        switch termination {
        case let .exited(status):
            diagnostic = "Command exited with status \(status)."
            message = !error.isEmpty ? error : (!output.isEmpty ? output : diagnostic)
        case let .signaled(signal):
            diagnostic = "Command terminated by signal \(signal)."
            message = diagnostic
        case let .timedOut(nanoseconds):
            diagnostic = "Command timed out after \(ContainerRuntimeProcessRunner.timeoutDescription(nanoseconds))."
            message = diagnostic
        case let .launchFailed(details):
            diagnostic = details
            message = details
        }
        let streams = [output, error].filter { !$0.isEmpty }
        let combined: [String]
        if case .exited = termination, !streams.isEmpty {
            combined = streams
        } else {
            combined = streams + [diagnostic]
        }
        return ContainerRuntimeCommandFailure(
            runtimeName: runtimeName,
            operation: operation,
            message: message,
            output: combined.joined(separator: "\n"),
            termination: termination
        )
    }
}

enum ContainerRuntimeProcessRunner {
    static func runCommand(
        commandPath: String,
        runtimeName: String,
        operation: ContainerRuntimeOperation,
        arguments: [String],
        timeoutNanoseconds: UInt64? = nil,
        debugLogger: OracleDebugLogger = .shared
    ) async throws -> ContainerRuntimeCommandResult {
        try Task.checkCancellation()
        let timeout = timeoutNanoseconds ?? operation.timeoutNanoseconds
        let process = Process()
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        defer {
            try? outputPipe.fileHandleForWriting.close()
            try? errorPipe.fileHandleForWriting.close()
        }

        if commandPath.hasPrefix("/") {
            process.executableURL = URL(fileURLWithPath: commandPath)
            process.arguments = arguments
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = [commandPath] + arguments
        }
        process.environment = commandEnvironment(commandPath: commandPath)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = outputPipe
        process.standardError = errorPipe

        let commandID = UUID().uuidString
        debugLogger.log("Runtime command starting", metadata: [
            "commandID": commandID,
            "runtime": runtimeName,
            "operation": operation.actionDescription,
            "commandPath": commandPath,
            "sanitizedArguments": redactedArguments(arguments).joined(separator: " "),
            "timeout": timeoutDescription(timeout)
        ])

        let clock = ContinuousClock()
        let started = clock.now
        let deadline = started.advanced(by: .nanoseconds(Int64(clamping: timeout)))
        let stdout = outputPipe.fileHandleForReading
        let stderr = errorPipe.fileHandleForReading
        guard makeNonblocking(stdout), makeNonblocking(stderr) else {
            try? stdout.close()
            try? stderr.close()
            debugLogger.log("Runtime command could not configure output pipes", metadata: ["commandID": commandID])
            return .init(stdout: Data(), stderr: Data(), termination: .launchFailed("Unable to configure runtime output pipes."))
        }
        let outputCollector = RuntimePipeOutputCollector(fileHandle: stdout)
        let errorCollector = RuntimePipeOutputCollector(fileHandle: stderr)

        func capture(reason: String) -> (stdout: Data, stderr: Data) {
            let output = outputCollector.stopAndCollect()
            let error = errorCollector.stopAndCollect()
            debugLogger.log("Runtime command finished", metadata: [
                "commandID": commandID,
                "outcome": reason,
                "elapsed": String(describing: started.duration(to: clock.now)),
                "stdoutBytes": String(output.count),
                "stderrBytes": String(error.count)
            ])
            return (output, error)
        }

        func finish(_ termination: ContainerRuntimeCommandResult.Termination, reason: String) -> ContainerRuntimeCommandResult {
            let streams = capture(reason: reason)
            return .init(stdout: streams.stdout, stderr: streams.stderr, termination: termination)
        }

        do {
            try process.run()
            debugLogger.log("Runtime command launched", metadata: [
                "commandID": commandID, "pid": String(process.processIdentifier)
            ])
        } catch {
            let result = finish(.launchFailed(error.localizedDescription), reason: "launch failure")
            try Task.checkCancellation()
            return result
        }

        do {
            while process.isRunning {
                try Task.checkCancellation()
                let now = clock.now
                if now >= deadline {
                    await terminateProcess(process)
                    try Task.checkCancellation()
                    return finish(.timedOut(timeout), reason: "timeout")
                }
                try await clock.sleep(until: min(now.advanced(by: .milliseconds(20)), deadline))
            }
            try Task.checkCancellation()
            let status = process.terminationStatus
            let exited = process.terminationReason == .exit
            return finish(exited ? .exited(status) : .signaled(status), reason: exited ? "exit \(status)" : "signal \(status)")
        } catch {
            await terminateProcess(process)
            _ = capture(reason: "cancelled")
            throw error
        }
    }

    private static func redactedArguments(_ arguments: [String]) -> [String] {
        var redactNext = false
        return arguments.map { argument in
            if redactNext {
                redactNext = false
                return "<redacted>"
            }
            if ["-e", "--env", "-H", "--host"].contains(argument) {
                redactNext = true
            } else if argument.hasPrefix("--env=") {
                return "--env=<redacted>"
            } else if argument.hasPrefix("--host=") {
                return "--host=<redacted>"
            } else if argument.hasPrefix("-e") {
                return "-e<redacted>"
            }
            return argument
        }
    }

    private static func makeNonblocking(_ fileHandle: FileHandle) -> Bool {
        let descriptor = fileHandle.fileDescriptor
        let flags = fcntl(descriptor, F_GETFL)
        return flags >= 0 && fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0
    }

    private static func terminateProcess(_ process: Process) async {
        guard process.isRunning else { return }
        process.terminate()
        if await waitForTermination(process) { return }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
        _ = await waitForTermination(process)
    }

    private static func waitForTermination(_ process: Process) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .milliseconds(200))
        while process.isRunning, clock.now < deadline {
            // Shutdown must still wait briefly when the calling task is cancelled.
            await withCheckedContinuation { continuation in
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(10)) {
                    continuation.resume()
                }
            }
        }
        return !process.isRunning
    }

    static func timeoutDescription(_ timeoutNanoseconds: UInt64) -> String {
        if timeoutNanoseconds < 1_000_000_000 {
            return "\(timeoutNanoseconds / 1_000_000) milliseconds"
        }
        let seconds = timeoutNanoseconds / 1_000_000_000
        if seconds >= 60, seconds.isMultiple(of: 60) {
            let minutes = seconds / 60
            return "\(minutes) minute\(minutes == 1 ? "" : "s")"
        }
        return "\(seconds) second\(seconds == 1 ? "" : "s")"
    }

    private static func commandEnvironment(commandPath: String) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        let inheritedPath = environment["PATH"] ?? ""
        var directories: [String] = []
        if commandPath.hasPrefix("/") {
            directories.append(URL(fileURLWithPath: commandPath).deletingLastPathComponent().path)
        }
        directories += DefaultContainerRuntimeDetector.systemPathDirectories()
        directories += ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        directories += inheritedPath.split(separator: ":").map(String.init)

        var seen = Set<String>()
        environment["PATH"] = directories
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .joined(separator: ":")
        return environment
    }
}

private final class RuntimePipeOutputCollector: @unchecked Sendable {
    private let descriptor: Int32
    private let queue = DispatchQueue(label: "com.oraclefreeapp.runtime-pipe-output")
    private let source: any DispatchSourceRead
    private var data = Data()
    private var finished = false

    init(fileHandle: FileHandle) {
        descriptor = fileHandle.fileDescriptor
        source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        source.setEventHandler { [weak self] in self?.drain(maxChunks: 8) }
        source.setCancelHandler { try? fileHandle.close() }
        source.resume()
    }

    func stopAndCollect() -> Data {
        queue.sync {
            // Drain the tail on the same queue; a descendant might still hold a write handle.
            drain(maxChunks: 64)
            finish()
            return data
        }
    }

    private func drain(maxChunks: Int) {
        guard !finished else { return }
        var buffer = [UInt8](repeating: 0, count: 16_384)
        for _ in 0..<maxChunks {
            let count = read(descriptor, &buffer, buffer.count)
            if count > 0 {
                data.append(buffer, count: count)
            } else if count == 0 {
                finish()
                return
            } else if errno != EINTR {
                if errno != EAGAIN, errno != EWOULDBLOCK { finish() }
                return
            }
        }
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        source.cancel()
    }
}
