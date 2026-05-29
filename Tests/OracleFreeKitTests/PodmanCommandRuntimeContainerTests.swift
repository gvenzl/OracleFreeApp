import Foundation
import Testing
@testable import OracleFreeKit

struct PodmanCommandRuntimeContainerTests {
    @Test func podmanRuntimeListsContainers() async throws {
        let runtime = PodmanCommandRuntime(commandRunner: { arguments in
            #expect(arguments == ["ps", "--all", "--format", "json"])
            return Data("""
            [
              {
                "Id": "container-1",
                "Names": ["oracle-free"],
                "Image": "container-registry.oracle.com/database/free:latest",
                "State": "running",
                "Status": "Up 5 seconds"
              }
            ]
            """.utf8)
        })

        let containers = try await runtime.listContainers()

        #expect(containers.count == 1)
        #expect(containers[0] == ContainerSummary(
            id: "container-1",
            name: "oracle-free",
            image: "container-registry.oracle.com/database/free:latest",
            state: "running",
            status: "Up 5 seconds"
        ))
    }

    @Test func podmanRuntimeReportsInvalidContainerJson() async {
        let runtime = PodmanCommandRuntime(commandRunner: { _ in
            Data("not-json".utf8)
        })

        await #expect(throws: ContainerRuntimeDataError.self) {
            _ = try await runtime.listContainers()
        }
    }

    @Test func podmanRuntimeReportsInvalidMachineJson() async {
        let runtime = PodmanCommandRuntime(commandRunner: { _ in
            Data("not-json".utf8)
        })

        await #expect(throws: ContainerRuntimeDataError.self) {
            _ = try await runtime.discoverMachines()
        }
    }

    @Test func podmanRuntimeStartsContainer() async throws {
        let recorder = CommandRecorder()
        let runtime = PodmanCommandRuntime(commandRunner: recorder.recordingRunner)

        try await runtime.startContainer(named: "oracle-free")

        #expect(await recorder.recordedArguments == [["start", "oracle-free"]])
    }

    @Test func podmanRuntimeStartsMachine() async throws {
        let recorder = CommandRecorder()
        let runtime = PodmanCommandRuntime(commandRunner: recorder.recordingRunner)

        try await runtime.startMachine(named: "podman-machine-default")

        #expect(await recorder.recordedArguments == [["machine", "start", "podman-machine-default"]])
    }

    @Test func podmanRuntimeDeletesVolume() async throws {
        let recorder = CommandRecorder()
        let runtime = PodmanCommandRuntime(commandRunner: recorder.recordingRunner)

        try await runtime.deleteVolume(named: "oracle-free-data")

        #expect(await recorder.recordedArguments == [["volume", "rm", "--force", "oracle-free-data"]])
    }

    @Test func podmanRuntimeLoadsContainerLogs() async throws {
        let runtime = PodmanCommandRuntime(commandRunner: { arguments in
            #expect(arguments == ["logs", "--tail", "120", "oracle-free"])
            return Data("startup logs".utf8)
        })

        let logs = try await runtime.containerLogs(named: "oracle-free")

        #expect(logs == "startup logs")
    }

    @Test func podmanRuntimeListsMachinesWhenConnectionNameIsMissing() async throws {
        let runtime = PodmanCommandRuntime(commandRunner: { arguments in
            #expect(arguments == ["machine", "list", "--format", "json"])
            return Data("""
            [
              {
                "Name": "podman-machine-default",
                "Default": true,
                "Running": false,
                "Starting": false,
                "RemoteUsername": "core"
              }
            ]
            """.utf8)
        })

        let machines = try await runtime.discoverMachines()

        #expect(machines == [
            PodmanMachine(
                id: "podman-machine-default",
                name: "podman-machine-default",
                isRunning: false,
                isDefault: true,
                connectionName: "podman-machine-default"
            )
        ])
    }

    @Test func podmanRuntimeUsesCompleteMachineJsonFromTimedOutMachineList() async throws {
        let runtime = PodmanCommandRuntime(commandRunner: { arguments in
            #expect(arguments == ["machine", "list", "--format", "json"])
            throw ContainerRuntimeCommandFailure(
                runtimeName: "Podman",
                operation: .listMachines,
                message: "Command timed out after 10 seconds.",
                output: """
                [
                  {
                    "Name": "podman-machine-default",
                    "Default": false,
                    "Running": true,
                    "Starting": false,
                    "ConnectionName": "podman-machine-default-root"
                  }
                ]
                Command timed out after 10 seconds.
                """
            )
        })

        let machines = try await runtime.discoverMachines()

        #expect(machines == [
            PodmanMachine(
                id: "podman-machine-default",
                name: "podman-machine-default",
                isRunning: true,
                isDefault: false,
                connectionName: "podman-machine-default-root"
            )
        ])
    }

    @Test func podmanRuntimeReportsMachineListTimeoutWhenCapturedJsonIsIncomplete() async {
        let runtime = PodmanCommandRuntime(commandRunner: { _ in
            throw ContainerRuntimeCommandFailure(
                runtimeName: "Podman",
                operation: .listMachines,
                message: "Command timed out after 10 seconds.",
                output: """
                [
                  {
                    "Name": "podman-machine-default",
                Command timed out after 10 seconds.
                """
            )
        })

        await #expect(throws: ContainerRuntimeCommandFailure.self) {
            _ = try await runtime.discoverMachines()
        }
    }

    @Test func podmanRuntimeDoesNotUseMachineJsonFromNonTimeoutFailures() async {
        let runtime = PodmanCommandRuntime(commandRunner: { _ in
            throw ContainerRuntimeCommandFailure(
                runtimeName: "Podman",
                operation: .listMachines,
                message: "permission denied",
                output: """
                [
                  {
                    "Name": "podman-machine-default",
                    "Default": true,
                    "Running": true
                  }
                ]
                """
            )
        })

        await #expect(throws: ContainerRuntimeCommandFailure.self) {
            _ = try await runtime.discoverMachines()
        }
    }

    @Test func podmanRuntimeCreatesContainerWithConfiguration() async throws {
        let configuration = OracleContainerConfiguration(
            containerName: "oracle-dev",
            image: "container-registry.oracle.com/database/free:latest-lite",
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
                ContainerEnvironmentVariable(name: "ORACLE_PWD", value: "LocalPassword123"),
                ContainerEnvironmentVariable(name: "ORACLE_CHARACTERSET", value: "AL32UTF8")
            ]
        )
        let recorder = CommandRecorder()
        let runtime = PodmanCommandRuntime(commandRunner: recorder.recordingRunner)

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
            "-e", "ORACLE_PWD=LocalPassword123",
            "-e", "ORACLE_CHARACTERSET=AL32UTF8",
            "container-registry.oracle.com/database/free:latest-lite"
        ]])
    }

    @Test func podmanRuntimeOmitsVolumeOptionWhenVolumeNameIsEmpty() async throws {
        let configuration = OracleContainerConfiguration(
            containerName: "oracle-dev",
            image: "container-registry.oracle.com/database/free:latest-lite",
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
                ContainerEnvironmentVariable(name: "ORACLE_PWD", value: "LocalPassword123"),
                ContainerEnvironmentVariable(name: "ORACLE_CHARACTERSET", value: "AL32UTF8")
            ]
        )
        let recorder = CommandRecorder()
        let runtime = PodmanCommandRuntime(commandRunner: recorder.recordingRunner)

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
            "-e", "ORACLE_PWD=LocalPassword123",
            "-e", "ORACLE_CHARACTERSET=AL32UTF8",
            "container-registry.oracle.com/database/free:latest-lite"
        ]])
    }

    @Test func podmanRuntimePropagatesReadableContainerErrors() async {
        let runtime = PodmanCommandRuntime(commandRunner: { _ in
            throw FakeContainerError(message: "container failure")
        })

        await #expect(throws: FakeContainerError.self) {
            _ = try await runtime.listContainers()
        }
    }

    @Test func podmanRuntimeWaitsForCommandsToComplete() async throws {
        let data = try await PodmanCommandRuntime.runPodmanCommand(
            commandPath: "/bin/sh",
            arguments: ["-c", "sleep 0.05; printf done"]
        )

        #expect(String(decoding: data, as: UTF8.self) == "done")
    }

    @Test func podmanRuntimeTimesOutUnfinishedCommands() async throws {
        do {
            _ = try await PodmanCommandRuntime.runPodmanCommand(
                commandPath: "/bin/sh",
                arguments: ["-c", "sleep 1"],
                timeoutNanoseconds: 10_000_000
            )
            Issue.record("Expected command timeout")
        } catch let failure as ContainerRuntimeCommandFailure {
            #expect(failure.errorDescription == "Timed out while trying to run container runtime command with Podman.")
            #expect(failure.commandOutput.contains("Command timed out after"))
        }
    }

    @Test func podmanRuntimeReturnsStandardOutputFromTimedOutCommandsWhenNoErrorWasWritten() async throws {
        let data = try await PodmanCommandRuntime.runPodmanCommand(
            commandPath: "/bin/sh",
            arguments: ["-c", "printf usable-output; sleep 1"],
            timeoutNanoseconds: 100_000_000
        )

        #expect(String(decoding: data, as: UTF8.self) == "usable-output")
    }

    @Test func podmanRuntimeIncludesCommandOutputInFailures() async throws {
        do {
            _ = try await PodmanCommandRuntime.runPodmanCommand(
                commandPath: "/bin/sh",
                arguments: ["-c", "printf stdout; printf stderr >&2; exit 7"]
            )
            Issue.record("Expected command failure")
        } catch let failure as ContainerRuntimeCommandFailure {
            #expect(failure.commandOutput == "stdout\nstderr")
        }
    }

    @Test func podmanRuntimeAddsResolvedCommandDirectoryToProcessPath() async throws {
        let fileManager = FileManager.default
        let rootURL = fileManager.temporaryDirectory.appendingPathComponent(
            "oracle-free-podman-env-\(UUID().uuidString)",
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

        let data = try await PodmanCommandRuntime.runPodmanCommand(
            commandPath: scriptURL.path,
            arguments: []
        )
        let pathDirectories = String(decoding: data, as: UTF8.self).split(separator: ":").map(String.init)

        #expect(pathDirectories.contains(binURL.path))
    }
}

private struct FakeContainerError: Error, LocalizedError {
    let message: String

    var errorDescription: String? {
        message
    }
}

private actor CommandRecorder {
    private(set) var recordedArguments: [[String]] = []

    func recordingRunner(arguments: [String]) async throws -> Data {
        recordedArguments.append(arguments)
        return Data()
    }
}
