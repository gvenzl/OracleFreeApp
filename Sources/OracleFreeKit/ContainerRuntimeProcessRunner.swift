import Foundation

enum ContainerRuntimeProcessRunner {
    static let defaultTimeoutNanoseconds: UInt64 = 10_000_000_000

    static func runCommand(
        commandPath: String,
        runtimeName: String,
        arguments: [String],
        timeoutNanoseconds: UInt64 = defaultTimeoutNanoseconds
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
                message: error.localizedDescription
            )
        }

        try await waitForProcess(
            process,
            runtimeName: runtimeName,
            arguments: arguments,
            timeoutNanoseconds: timeoutNanoseconds
        )

        let outputData = outputPipe.fileHandleForReading.readDataToEndOfFile()
        let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()

        guard process.terminationStatus == 0 else {
            let message = String(decoding: errorData, as: UTF8.self)
            throw ContainerRuntimeCommandFailure(
                runtimeName: runtimeName,
                operation: ContainerRuntimeOperation(arguments: arguments),
                message: message
            )
        }

        return outputData
    }

    private static func waitForProcess(
        _ process: Process,
        runtimeName: String,
        arguments: [String],
        timeoutNanoseconds: UInt64
    ) async throws {
        let pollIntervalNanoseconds: UInt64 = 50_000_000
        var elapsedNanoseconds: UInt64 = 0

        while process.isRunning {
            guard elapsedNanoseconds < timeoutNanoseconds else {
                process.terminate()
                throw ContainerRuntimeCommandFailure(
                    runtimeName: runtimeName,
                    operation: ContainerRuntimeOperation(arguments: arguments),
                    message: "Command timed out."
                )
            }

            let remainingNanoseconds = timeoutNanoseconds - elapsedNanoseconds
            let intervalNanoseconds = min(pollIntervalNanoseconds, remainingNanoseconds)

            do {
                try await Task.sleep(nanoseconds: intervalNanoseconds)
            } catch {
                if process.isRunning {
                    process.terminate()
                }
                throw error
            }

            elapsedNanoseconds += intervalNanoseconds
        }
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
