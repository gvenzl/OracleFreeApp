import Foundation

enum ContainerRuntimeProcessRunner {
    static func runCommand(
        commandPath: String,
        runtimeName: String,
        arguments: [String]
    ) async throws -> Data {
        let process = Process()
        let outputPipe = Pipe()
        let errorPipe = Pipe()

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

        do {
            try process.run()
        } catch {
            throw ContainerRuntimeCommandFailure(
                runtimeName: runtimeName,
                operation: ContainerRuntimeOperation(arguments: arguments),
                message: error.localizedDescription,
                output: error.localizedDescription
            )
        }

        try await waitForProcess(process)

        let outputData = outputPipe.fileHandleForReading.readDataToEndOfFile()
        let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(decoding: outputData, as: UTF8.self)
        let errorOutput = String(decoding: errorData, as: UTF8.self)

        guard process.terminationStatus == 0 else {
            let message = Self.failureMessage(
                output: output,
                errorOutput: errorOutput,
                terminationStatus: process.terminationStatus
            )
            let commandOutput = Self.commandOutput(output: output, errorOutput: errorOutput)
            throw ContainerRuntimeCommandFailure(
                runtimeName: runtimeName,
                operation: ContainerRuntimeOperation(arguments: arguments),
                message: message,
                output: commandOutput
            )
        }

        return outputData
    }

    private static func waitForProcess(_ process: Process) async throws {
        let pollIntervalNanoseconds: UInt64 = 50_000_000

        while process.isRunning {
            do {
                try await Task.sleep(nanoseconds: pollIntervalNanoseconds)
            } catch {
                if process.isRunning {
                    process.terminate()
                }
                throw error
            }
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
