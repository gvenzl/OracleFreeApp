import Foundation
import Testing
@testable import OracleFreeKit

struct DockerCommandRuntimeContainerTests {
    @Test func dockerRuntimeListsContainersFromLineDelimitedJson() async throws {
        let runtime = DockerCommandRuntime(commandRunner: { arguments in
            #expect(arguments == ["ps", "--all", "--format", "json"])
            return Data("""
            {"ID":"container-1","Names":"oracle-free","Image":"ghcr.io/gvenzl/oracle-free","State":"running","Status":"Up 5 seconds (healthy)"}
            {"ID":"container-2","Names":"other-container","Image":"busybox","State":"exited","Status":"Exited (0)"}
            """.utf8)
        })

        let containers = try await runtime.listContainers()

        #expect(containers == [
            ContainerSummary(
                id: "container-1",
                name: "oracle-free",
                image: "ghcr.io/gvenzl/oracle-free",
                state: "running",
                status: "Up 5 seconds (healthy)"
            ),
            ContainerSummary(
                id: "container-2",
                name: "other-container",
                image: "busybox",
                state: "exited",
                status: "Exited (0)"
            )
        ])
    }

    @Test func dockerRuntimeReportsInvalidContainerJson() async {
        let runtime = DockerCommandRuntime(commandRunner: { _ in
            Data("not-json".utf8)
        })

        await #expect(throws: ContainerRuntimeDataError.self) {
            _ = try await runtime.listContainers()
        }
    }

    @Test func dockerRuntimeCreatesContainerWithConfiguration() async throws {
        let configuration = OracleContainerConfiguration(
            containerName: "oracle-dev",
            image: "ghcr.io/gvenzl/oracle-free:slim",
            databasePort: 1521,
            hostPort: 11521,
            volumeName: "oracle-dev-data",
            healthCheck: ContainerHealthCheckConfiguration(
                command: "healthcheck.sh",
                interval: "10s",
                timeout: "5s",
                retries: 10
            ),
            environmentVariables: [
                ContainerEnvironmentVariable(name: "ORACLE_PASSWORD", value: "LocalPassword123")
            ]
        )
        let recorder = CommandRecorder()
        let runtime = DockerCommandRuntime(commandRunner: recorder.recordingRunner)

        try await runtime.createContainer(configuration: configuration)

        #expect(await recorder.recordedArguments == [[
            "run",
            "--detach",
            "--name", "oracle-dev",
            "--publish", "11521:1521",
            "--volume", "oracle-dev-data:/opt/oracle/oradata",
            "--health-cmd", "healthcheck.sh",
            "--health-interval", "10s",
            "--health-timeout", "5s",
            "--health-retries", "10",
            "-e", "ORACLE_PASSWORD=LocalPassword123",
            "ghcr.io/gvenzl/oracle-free:slim"
        ]])
    }

    @Test func dockerRuntimeOmitsVolumeOptionWhenVolumeNameIsEmpty() async throws {
        let configuration = OracleContainerConfiguration(
            containerName: "oracle-dev",
            image: "ghcr.io/gvenzl/oracle-free:slim",
            databasePort: 1521,
            hostPort: 11521,
            volumeName: "",
            healthCheck: ContainerHealthCheckConfiguration(
                command: "healthcheck.sh",
                interval: "10s",
                timeout: "5s",
                retries: 10
            ),
            environmentVariables: [
                ContainerEnvironmentVariable(name: "ORACLE_PASSWORD", value: "LocalPassword123")
            ]
        )
        let recorder = CommandRecorder()
        let runtime = DockerCommandRuntime(commandRunner: recorder.recordingRunner)

        try await runtime.createContainer(configuration: configuration)

        #expect(await recorder.recordedArguments == [[
            "run",
            "--detach",
            "--name", "oracle-dev",
            "--publish", "11521:1521",
            "--health-cmd", "healthcheck.sh",
            "--health-interval", "10s",
            "--health-timeout", "5s",
            "--health-retries", "10",
            "-e", "ORACLE_PASSWORD=LocalPassword123",
            "ghcr.io/gvenzl/oracle-free:slim"
        ]])
    }

    @Test func dockerRuntimeStartsContainer() async throws {
        let recorder = CommandRecorder()
        let runtime = DockerCommandRuntime(commandRunner: recorder.recordingRunner)

        try await runtime.startContainer(named: "oracle-free")

        #expect(await recorder.recordedArguments == [["start", "oracle-free"]])
    }

    @Test func dockerRuntimeDeletesVolume() async throws {
        let recorder = CommandRecorder()
        let runtime = DockerCommandRuntime(commandRunner: recorder.recordingRunner)

        try await runtime.deleteVolume(named: "oracle-free-data")

        #expect(await recorder.recordedArguments == [["volume", "rm", "--force", "oracle-free-data"]])
    }

    @Test func dockerRuntimeLoadsContainerLogs() async throws {
        let runtime = DockerCommandRuntime(commandRunner: { arguments in
            #expect(arguments == ["logs", "--tail", "120", "oracle-free"])
            return Data("startup logs".utf8)
        })

        let logs = try await runtime.containerLogs(named: "oracle-free")

        #expect(logs == "startup logs")
    }

    @Test func dockerRuntimeWaitsForCommandsToComplete() async throws {
        let data = try await DockerCommandRuntime.runCommand(
            commandPath: "/bin/sh",
            arguments: ["-c", "sleep 0.05; printf done"]
        )

        #expect(String(decoding: data, as: UTF8.self) == "done")
    }

    @Test func dockerRuntimeTimesOutUnfinishedCommands() async throws {
        do {
            _ = try await DockerCommandRuntime.runCommand(
                commandPath: "/bin/sh",
                arguments: ["-c", "sleep 1"],
                timeoutNanoseconds: 10_000_000
            )
            Issue.record("Expected command timeout")
        } catch let failure as ContainerRuntimeCommandFailure {
            #expect(failure.errorDescription == "Timed out while trying to run container runtime command with Docker.")
            #expect(failure.commandOutput.contains("Command timed out after"))
        }
    }

    @Test func dockerRuntimeReturnsStandardOutputFromTimedOutCommandsWhenNoErrorWasWritten() async throws {
        let data = try await DockerCommandRuntime.runCommand(
            commandPath: "/bin/sh",
            arguments: ["-c", "printf usable-output; sleep 1"],
            timeoutNanoseconds: 100_000_000
        )

        #expect(String(decoding: data, as: UTF8.self) == "usable-output")
    }

    @Test func dockerRuntimeKeepsTimeoutFailuresWhenTimedOutCommandsWriteStandardError() async throws {
        do {
            _ = try await DockerCommandRuntime.runCommand(
                commandPath: "/bin/sh",
                arguments: ["-c", "printf usable-output; printf warning >&2; sleep 1"],
                timeoutNanoseconds: 100_000_000
            )
            Issue.record("Expected command timeout")
        } catch let failure as ContainerRuntimeCommandFailure {
            #expect(failure.commandOutput.contains("usable-output"))
            #expect(failure.commandOutput.contains("warning"))
            #expect(failure.commandOutput.contains("Command timed out after"))
        }
    }

    @Test func dockerRuntimeIncludesCommandOutputInFailures() async throws {
        do {
            _ = try await DockerCommandRuntime.runCommand(
                commandPath: "/bin/sh",
                arguments: ["-c", "printf stdout; printf stderr >&2; exit 7"]
            )
            Issue.record("Expected command failure")
        } catch let failure as ContainerRuntimeCommandFailure {
            #expect(failure.commandOutput == "stdout\nstderr")
        }
    }

    @Test func dockerRuntimeAddsResolvedCommandDirectoryToProcessPath() async throws {
        let fileManager = FileManager.default
        let rootURL = fileManager.temporaryDirectory.appendingPathComponent(
            "oracle-free-docker-env-\(UUID().uuidString)",
            isDirectory: true
        )
        let binURL = rootURL.appendingPathComponent("bin", isDirectory: true)
        let scriptURL = binURL.appendingPathComponent("print-path")

        try fileManager.createDirectory(at: binURL, withIntermediateDirectories: true)
        defer {
            try? fileManager.removeItem(at: rootURL)
        }

        try """
        #!/bin/sh
        printf '%s' "$PATH"
        """.write(to: scriptURL, atomically: true, encoding: .utf8)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let data = try await DockerCommandRuntime.runCommand(
            commandPath: scriptURL.path,
            arguments: []
        )
        let pathDirectories = String(decoding: data, as: UTF8.self).split(separator: ":").map(String.init)

        #expect(pathDirectories.contains(binURL.path))
    }
}

private actor CommandRecorder {
    private(set) var recordedArguments: [[String]] = []

    func recordingRunner(arguments: [String]) async throws -> Data {
        recordedArguments.append(arguments)
        return Data()
    }
}
