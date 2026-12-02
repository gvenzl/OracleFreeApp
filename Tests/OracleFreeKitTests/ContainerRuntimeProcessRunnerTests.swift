import Foundation
import Testing
@testable import OracleFreeKit

struct ContainerRuntimeProcessRunnerTests {
    @Test func runnerReturnsSeparateStreamsAndExitStatus() async throws {
        let result = try await run("printf stdout; printf stderr >&2; exit 7")
        #expect(result.termination == .exited(7))
        #expect(result.stdout == Data("stdout".utf8))
        #expect(result.stderr == Data("stderr".utf8))
        #expect(result.failure(runtimeName: "TestRuntime", operation: .listContainers).commandOutput == "stdout\nstderr")
    }

    @Test func runnerKeepsTimeoutWhenAMutationPrintsStdout() async throws {
        let result = try await run("printf container-id; exec sleep 3", operation: .createContainer, timeout: 150_000_000)
        #expect(result.termination == .timedOut(150_000_000))
        #expect(result.stdout == Data("container-id".utf8))
        #expect(result.stderr.isEmpty)
        let failure = result.failure(runtimeName: "TestRuntime", operation: .createContainer)
        #expect(failure.operation == .createContainer)
        #expect(failure.commandOutput.contains("container-id"))
        #expect(failure.commandOutput.contains("Command timed out after"))
    }

    @Test func runnerDoesNotWaitForInheritedPipesAfterExitOrTimeout() async throws {
        let clock = ContinuousClock()
        let start = clock.now
        let completed = try await run("printf done; sleep 3 & exit 0")
        let timedOut = try await run("printf pending; printf warning >&2; sleep 3 & exec sleep 3", timeout: 150_000_000)
        #expect(start.duration(to: clock.now) < .seconds(2))
        #expect(completed.termination == .exited(0))
        #expect(completed.stdout == Data("done".utf8))
        #expect(timedOut.termination == .timedOut(150_000_000))
        #expect(timedOut.stdout == Data("pending".utf8))
        #expect(timedOut.stderr == Data("warning".utf8))
    }

    @Test func runnerCancelsAfterChildStartsWithInheritedPipes() async throws {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: marker) }
        let task = Task {
            try await ContainerRuntimeProcessRunner.runCommand(
                commandPath: "/bin/sh",
                runtimeName: "TestRuntime",
                operation: .listContainers,
                arguments: ["-c", "trap '' TERM; sleep 3 & printf ready > \"$1\"; exec sleep 3", "sh", marker.path]
            )
        }
        defer { task.cancel() }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while !FileManager.default.fileExists(atPath: marker.path), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(FileManager.default.fileExists(atPath: marker.path))
        let start = clock.now
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(start.duration(to: clock.now) < .seconds(1))
    }

    @Test func runnerPreservesOrderAndEveryByteOfBurstOutput() async throws {
        let result = try await run("""
        /usr/bin/awk 'BEGIN { for (i=0; i<20000; i++) printf "out:%06d\\n", i }'
        /usr/bin/awk 'BEGIN { for (i=19999; i>=0; i--) printf "err:%06d\\n", i }' >&2
        """)
        #expect(result.termination == .exited(0))
        let lines = (0..<20_000).map { String(format: "%06d", $0) }
        #expect(result.stdout == Data(lines.map { "out:\($0)\n" }.joined().utf8))
        #expect(result.stderr == Data(lines.reversed().map { "err:\($0)\n" }.joined().utf8))
    }

    @Test func runnerRedactsWholeEnvironmentArgumentsAndNeverLogsOutput() async throws {
        let logURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: logURL) }
        let logger = OracleDebugLogger(isEnabled: true, logFileURL: logURL)
        let result = try await ContainerRuntimeProcessRunner.runCommand(
            commandPath: "/bin/sh",
            runtimeName: "TestRuntime",
            operation: .createContainer,
            arguments: ["-c", "printf '%s' \"$2\"; printf '%s' \"$4\" >&2; exit 7", "sh",
                        "-e", "ORACLE_PASSWORD=multi word\npassword suffix",
                        "--env", "CUSTOM_TOKEN=custom token secret", "--env=ANOTHER=inline secret",
                        "--host", "tcp://user:host-credential@example.test"],
            debugLogger: logger
        )
        #expect(!result.stdout.isEmpty)
        #expect(!result.stderr.isEmpty)
        logger.flush()
        let log = try String(contentsOf: logURL, encoding: .utf8)
        #expect(log.contains("<redacted>"))
        #expect(log.contains("stdoutBytes="))
        #expect(log.contains("stderrBytes="))
        for secret in ["ORACLE_PASSWORD", "multi word", "password suffix", "CUSTOM_TOKEN", "custom token secret",
                       "inline secret", "host-credential"] {
            #expect(!log.contains(secret))
        }
    }

    @Test func runnerEnrichesLookupPathWithResolvedCommandDirectory() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let script = directory.appendingPathComponent("print-path")
        try "#!/bin/sh\nprintf '%s' \"$PATH\"\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let result = try await ContainerRuntimeProcessRunner.runCommand(
            commandPath: script.path,
            runtimeName: "TestRuntime",
            operation: .listContainers,
            arguments: []
        )
        #expect(result.termination == .exited(0))
        let path = String(decoding: result.stdout, as: UTF8.self)
        #expect(path.split(separator: ":").map { URL(fileURLWithPath: String($0)).standardizedFileURL.path }
            .contains(directory.standardizedFileURL.path))
    }

    private func run(
        _ script: String,
        operation: ContainerRuntimeOperation = .listContainers,
        timeout: UInt64 = 2_000_000_000
    ) async throws -> ContainerRuntimeCommandResult {
        try await ContainerRuntimeProcessRunner.runCommand(
            commandPath: "/bin/sh",
            runtimeName: "TestRuntime",
            operation: operation,
            arguments: ["-c", script],
            timeoutNanoseconds: timeout
        )
    }
}
