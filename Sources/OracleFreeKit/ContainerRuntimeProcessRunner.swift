import Darwin
import Foundation

enum ContainerRuntimeProcessRunner {
    static func runCommand(
        commandPath: String,
        runtimeName: String,
        arguments: [String],
        timeoutNanoseconds: UInt64? = nil
    ) async throws -> Data {
        let operation = ContainerRuntimeOperation(arguments: arguments)
        let effectiveTimeoutNanoseconds = timeoutNanoseconds ?? operation.timeoutNanoseconds
        let process = Process()
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        let outputCollector = RuntimePipeOutputCollector(fileHandle: outputPipe.fileHandleForReading)
        let errorCollector = RuntimePipeOutputCollector(fileHandle: errorPipe.fileHandleForReading)
        let commandLine = ([commandPath] + arguments).joined(separator: " ")

        if commandPath.hasPrefix("/") {
            process.executableURL = URL(fileURLWithPath: commandPath)
            process.arguments = arguments
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = [commandPath] + arguments
        }
        process.environment = commandEnvironment(commandPath: commandPath)
        process.standardOutput = outputPipe
        process.standardError = errorPipe
        outputCollector.start()
        errorCollector.start()
        OracleDebugLogger.shared.log("Runtime command starting", metadata: [
            "runtime": runtimeName,
            "operation": operation.actionDescription,
            "commandPath": commandPath,
            "arguments": arguments.joined(separator: " "),
            "commandLine": commandLine,
            "timeout": timeoutDescription(effectiveTimeoutNanoseconds),
            "PATH": process.environment?["PATH"] ?? ""
        ])

        do {
            try process.run()
            OracleDebugLogger.shared.log("Runtime command launched", metadata: [
                "runtime": runtimeName,
                "operation": operation.actionDescription,
                "pid": String(process.processIdentifier),
                "commandLine": commandLine
            ])
        } catch {
            outputCollector.stopAndCollect()
            errorCollector.stopAndCollect()
            OracleDebugLogger.shared.log("Runtime command failed to launch", metadata: [
                "runtime": runtimeName,
                "operation": operation.actionDescription,
                "commandLine": commandLine,
                "error": error.localizedDescription
            ])
            throw ContainerRuntimeCommandFailure(
                runtimeName: runtimeName,
                operation: operation,
                message: error.localizedDescription,
                output: error.localizedDescription
            )
        }

        let completed = try await waitForProcess(
            process,
            timeoutNanoseconds: effectiveTimeoutNanoseconds
        )

        let outputData = outputCollector.stopAndCollect()
        let errorData = errorCollector.stopAndCollect()
        let output = String(decoding: outputData, as: UTF8.self)
        let errorOutput = String(decoding: errorData, as: UTF8.self)

        guard completed else {
            if hasUsableTimedOutOutput(output: output, errorOutput: errorOutput) {
                OracleDebugLogger.shared.log("Runtime command timed out with usable output", metadata: [
                    "runtime": runtimeName,
                    "operation": operation.actionDescription,
                    "commandLine": commandLine,
                    "stdout": output,
                    "stderr": errorOutput
                ])
                return outputData
            }

            let timeoutMessage = "Command timed out after \(timeoutDescription(effectiveTimeoutNanoseconds))."
            let capturedOutput = Self.commandOutput(output: output, errorOutput: errorOutput)
            let commandOutput = capturedOutput.isEmpty ? timeoutMessage : "\(capturedOutput)\n\(timeoutMessage)"
            OracleDebugLogger.shared.log("Runtime command timed out", metadata: [
                "runtime": runtimeName,
                "operation": operation.actionDescription,
                "commandLine": commandLine,
                "stdout": output,
                "stderr": errorOutput,
                "message": timeoutMessage
            ])
            throw ContainerRuntimeCommandFailure(
                runtimeName: runtimeName,
                operation: operation,
                message: timeoutMessage,
                output: commandOutput
            )
        }

        guard process.terminationStatus == 0 else {
            let message = Self.failureMessage(
                output: output,
                errorOutput: errorOutput,
                terminationStatus: process.terminationStatus
            )
            let commandOutput = Self.commandOutput(output: output, errorOutput: errorOutput)
            OracleDebugLogger.shared.log("Runtime command failed", metadata: [
                "runtime": runtimeName,
                "operation": operation.actionDescription,
                "commandLine": commandLine,
                "terminationStatus": String(process.terminationStatus),
                "stdout": output,
                "stderr": errorOutput,
                "message": message
            ])
            throw ContainerRuntimeCommandFailure(
                runtimeName: runtimeName,
                operation: operation,
                message: message,
                output: commandOutput
            )
        }

        OracleDebugLogger.shared.log("Runtime command completed", metadata: [
            "runtime": runtimeName,
            "operation": operation.actionDescription,
            "commandLine": commandLine,
            "terminationStatus": String(process.terminationStatus),
            "stdout": output,
            "stderr": errorOutput
        ])
        return outputData
    }

    private static func waitForProcess(
        _ process: Process,
        timeoutNanoseconds: UInt64
    ) async throws -> Bool {
        let pollIntervalNanoseconds: UInt64 = 50_000_000
        var elapsedNanoseconds: UInt64 = 0

        while process.isRunning {
            if elapsedNanoseconds >= timeoutNanoseconds {
                await terminateProcess(process)
                return false
            }

            let remainingNanoseconds = timeoutNanoseconds - elapsedNanoseconds
            let sleepNanoseconds = min(pollIntervalNanoseconds, remainingNanoseconds)

            do {
                try await Task.sleep(nanoseconds: sleepNanoseconds)
                elapsedNanoseconds += sleepNanoseconds
            } catch {
                if process.isRunning {
                    await terminateProcess(process)
                }
                throw error
            }
        }

        return true
    }

    private static func terminateProcess(_ process: Process) async {
        let pollIntervalNanoseconds: UInt64 = 50_000_000
        let gracefulExitPolls = 40

        if process.isRunning {
            OracleDebugLogger.shared.log("Terminating timed-out runtime command", metadata: [
                "pid": String(process.processIdentifier)
            ])
            process.terminate()
        }

        for _ in 0..<gracefulExitPolls {
            guard process.isRunning else {
                return
            }

            try? await Task.sleep(nanoseconds: pollIntervalNanoseconds)
        }

        if process.isRunning {
            OracleDebugLogger.shared.log("Force-killing timed-out runtime command", metadata: [
                "pid": String(process.processIdentifier)
            ])
            kill(process.processIdentifier, SIGKILL)
        }

        for _ in 0..<gracefulExitPolls {
            guard process.isRunning else {
                return
            }

            try? await Task.sleep(nanoseconds: pollIntervalNanoseconds)
        }
    }

    private static func failureMessage(
        output: String,
        errorOutput: String,
        terminationStatus: Int32
    ) -> String {
        let trimmedErrorOutput = errorOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedErrorOutput.isEmpty {
            return trimmedErrorOutput
        }

        let trimmedOutput = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedOutput.isEmpty {
            return trimmedOutput
        }

        return "Command exited with status \(terminationStatus)."
    }

    private static func commandOutput(output: String, errorOutput: String) -> String {
        [
            output.trimmingCharacters(in: .whitespacesAndNewlines),
            errorOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        ]
        .filter { !$0.isEmpty }
        .joined(separator: "\n")
    }

    private static func hasUsableTimedOutOutput(output: String, errorOutput: String) -> Bool {
        !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && errorOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func timeoutDescription(_ timeoutNanoseconds: UInt64) -> String {
        if timeoutNanoseconds < 1_000_000_000 {
            return "\(timeoutNanoseconds / 1_000_000) milliseconds"
        }

        let timeoutSeconds = timeoutNanoseconds / 1_000_000_000
        if timeoutSeconds >= 60, timeoutSeconds.isMultiple(of: 60) {
            let timeoutMinutes = timeoutSeconds / 60
            return "\(timeoutMinutes) minute\(timeoutMinutes == 1 ? "" : "s")"
        }

        return "\(timeoutSeconds) second\(timeoutSeconds == 1 ? "" : "s")"
    }

    private static func commandEnvironment(commandPath: String) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        let inheritedPath = environment["PATH"] ?? ""
        var pathDirectories: [String] = []

        if commandPath.hasPrefix("/") {
            pathDirectories.append(URL(fileURLWithPath: commandPath).deletingLastPathComponent().path)
        }

        pathDirectories += DefaultContainerRuntimeDetector.systemPathDirectories()
        pathDirectories += [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin"
        ]
        pathDirectories += inheritedPath.split(separator: ":").map(String.init)

        var uniquePathDirectories: [String] = []
        for pathDirectory in pathDirectories {
            let trimmedDirectory = pathDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedDirectory.isEmpty, !uniquePathDirectories.contains(trimmedDirectory) else {
                continue
            }

            uniquePathDirectories.append(trimmedDirectory)
        }

        environment["PATH"] = uniquePathDirectories.joined(separator: ":")
        return environment
    }
}

private final class RuntimePipeOutputCollector: @unchecked Sendable {
    private let fileHandle: FileHandle
    private let queue = DispatchQueue(label: "com.oraclefreeapp.runtime-pipe-output")
    private var data = Data()

    init(fileHandle: FileHandle) {
        self.fileHandle = fileHandle
    }

    func start() {
        fileHandle.readabilityHandler = { [weak self] fileHandle in
            let availableData = fileHandle.availableData
            guard !availableData.isEmpty else {
                return
            }

            self?.append(availableData)
        }
    }

    @discardableResult
    func stopAndCollect() -> Data {
        fileHandle.readabilityHandler = nil
        let drainedData = drainAvailableDataWithoutBlocking()

        return queue.sync {
            data.append(drainedData)
            return data
        }
    }

    private func append(_ chunk: Data) {
        queue.async {
            self.data.append(chunk)
        }
    }

    private func drainAvailableDataWithoutBlocking() -> Data {
        let fileDescriptor = fileHandle.fileDescriptor
        let existingFlags = fcntl(fileDescriptor, F_GETFL)
        guard existingFlags >= 0 else {
            return Data()
        }

        _ = fcntl(fileDescriptor, F_SETFL, existingFlags | O_NONBLOCK)
        defer {
            _ = fcntl(fileDescriptor, F_SETFL, existingFlags)
        }

        var drainedData = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)

        while true {
            let bytesRead = read(fileDescriptor, &buffer, buffer.count)
            if bytesRead > 0 {
                drainedData.append(buffer, count: bytesRead)
            } else if bytesRead == 0 {
                break
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                break
            } else {
                break
            }
        }

        return drainedData
    }
}
