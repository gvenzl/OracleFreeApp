import Foundation
import Testing
@testable import OracleFreeKit

struct PodmanCommandRuntimeContainerTests {
    @Test(arguments: [
        (#"Error: no such container "oracle-free""#, true),
        (#"Error: no such container "ORACLE-FREE""#, false),
        (#"Error: no such container "somewhere-else""#, false),
        (#"Error: no such container "oracle-free": permission denied"#, false),
        ("Error: unable to connect to Podman", false)
    ])
    func podmanInspectRecognizesOnlyTheExactQuotedMissingContainer(
        message: String, isMissing: Bool
    ) async throws {
        let runtime = PodmanCommandRuntime(resultRunner: { operation, arguments in
            #expect(operation == .inspectContainer)
            #expect(arguments == ["container", "inspect", "--", "oracle-free"])
            return .init(stdout: Data("[]\n".utf8), stderr: Data("\(message)\n".utf8), termination: .exited(125))
        })
        if isMissing {
            #expect(try await runtime.inspectContainer(named: "oracle-free") == nil)
        } else {
            await #expect(throws: ContainerRuntimeCommandFailure.self) {
                _ = try await runtime.inspectContainer(named: "oracle-free")
            }
        }
    }

    @Test(arguments: ["[]", "[", "[]\nextra", "null"]) func podmanRecoversOnlyCompleteStructuredDiscovery(json: String) async throws {
        let runtime = PodmanCommandRuntime(resultRunner: { operation, _ in
            #expect(operation == .listContainers)
            return .init(stdout: Data(json.utf8), stderr: Data(), termination: .timedOut(10_000_000_000))
        })
        if json == "[]" {
            #expect(try await runtime.listContainers() == [])
        } else {
            await #expect(throws: ContainerRuntimeCommandFailure.self) { _ = try await runtime.listContainers() }
        }
    }

    @Test func podmanNeverRecoversMutationsOrDiscoveryWithStderr() async {
        let runtime = PodmanCommandRuntime(resultRunner: { operation, _ in
            switch operation {
            case .listMachines:
                return .init(stdout: Data("[]".utf8), stderr: Data("warning".utf8), termination: .timedOut(operation.timeoutNanoseconds))
            case .createContainer:
                return .init(stdout: Data("container-id".utf8), stderr: Data(), termination: .timedOut(operation.timeoutNanoseconds))
            default:
                Issue.record("Unexpected typed operation")
                return .init(stdout: Data(), stderr: Data(), termination: .exited(1))
            }
        })
        await #expect(throws: ContainerRuntimeCommandFailure.self) { _ = try await runtime.discoverMachines() }
        do {
            try await runtime.createContainer(configuration: .default)
            Issue.record("A timed-out creation cannot be treated as complete")
        } catch let failure as ContainerRuntimeCommandFailure {
            #expect(failure.operation == .createContainer)
            #expect(failure.termination == .timedOut(60_000_000_000))
            #expect(failure.commandOutput.contains("container-id"))
        } catch {
            Issue.record("Expected a runtime command failure")
        }
    }

    @Test func realPodmanRuntimeCannotRunContainersAgainstTheUnselectedDefault() async {
        let runtime = PodmanCommandRuntime(commandPath: "/bin/false")
        await #expect(throws: ContainerRuntimeDataError.podmanMachineRequired) { _ = try await runtime.listContainers() }
    }

    @Test(arguments: [false, true]) func selectedPodmanMachineBindsEveryContainerOperation(rootful: Bool) async throws {
        let connection = rootful ? "selected-root" : "selected"
        let recorder = CommandRecorder()
        let runtime = PodmanCommandRuntime(commandRunner: { arguments in
            _ = try await recorder.recordingRunner(arguments: arguments)
            switch arguments {
            case ["machine", "inspect", "selected"]:
                return Data("""
                [{"Name":"selected","Rootful":\(rootful),"SSHConfig":{"Port":53298,"RemoteUsername":"core","IdentityPath":"/path/key"}}]
                """.utf8)
            case ["system", "connection", "list", "--format", "json"]:
                return Data("""
                [{"Name":"elsewhere","URI":"ssh://root@127.0.0.1:55555/run/podman/podman.sock","Identity":"/path/key","Default":true},
                 {"Name":"selected","URI":"ssh://core@127.0.0.1:53298/run/user/501/podman/podman.sock","Identity":"/path/key"},
                 {"Name":"selected-root","URI":"ssh://root@127.0.0.1:53298/run/podman/podman.sock","Identity":"/path/key"}]
                """.utf8)
            case ["--connection", connection, "info", "--format", "json"]:
                return Data("""
                {"host":{"security":{"rootless":\(!rootful)}}}
                """.utf8)
            case ["--connection", connection, "ps", "--all", "--format", "json"]:
                return Data("[]".utf8)
            case ["--connection", connection, "ps", "--all", "--filter", "label=com.gvenzl.OracleFreeApp.managed=true", "--quiet", "--no-trunc"]:
                return Data("full-id\n".utf8)
            case ["--connection", connection, "container", "inspect", "--", "oracle-free"],
                 ["--connection", connection, "container", "inspect", "--", "full-id"]:
                return Data("""
                [{"Id":"full-id","Name":"oracle-free","ImageName":"ghcr.io/gvenzl/oracle-free",
                  "State":{"Status":"running","Healthcheck":{"Status":"starting"}},
                  "Config":{"Labels":{"com.gvenzl.OracleFreeApp.managed":"true"}}}]
                """.utf8)
            default:
                return Data()
            }
        })

        try await runtime.startMachine(named: "selected")
        let bound = try await runtime.containerRuntime(for: selectedMachine)
        _ = try await bound.listContainers()
        let inspection = try await bound.inspectContainer(named: "oracle-free")
        #expect(inspection?.health == "starting")
        #expect(inspection?.summary.id == "full-id")
        #expect(try await bound.findManagedContainers() == inspection.map { [$0] })
        try await bound.createContainer(configuration: .default)
        try await bound.startContainer(named: "full-id")
        try await bound.stopContainer(named: "full-id")
        _ = try await bound.containerLogs(named: "full-id")
        try await bound.deleteContainer(named: "full-id")
        try await bound.deleteVolume(named: "oracle-free-data")

        let calls = await recorder.recordedArguments
        #expect(calls.prefix(3) == [
            ["machine", "start", "selected"],
            ["machine", "inspect", "selected"],
            ["system", "connection", "list", "--format", "json"]
        ])
        #expect(calls.dropFirst(3).allSatisfy { Array($0.prefix(2)) == ["--connection", connection] })
        #expect(calls.dropFirst(3).compactMap { $0.dropFirst(2).first } ==
            ["info", "ps", "container", "ps", "container", "run", "start", "stop", "logs", "rm", "volume"])
    }

    @Test(arguments: [false, true]) func podmanRejectsWrongMachineEndpointOrRootMode(wrongEndpoint: Bool) async {
        let runtime = PodmanCommandRuntime(commandRunner: { arguments in
            switch arguments.first {
            case "machine":
                return Data("""
                [{"Name":"selected","Rootful":true,"SSHConfig":{"Port":53298,"RemoteUsername":"core","IdentityPath":"/path/key"}}]
                """.utf8)
            case "system":
                let port = wrongEndpoint ? 55555 : 53298
                return Data("""
                [{"Name":"selected-root","URI":"ssh://root@127.0.0.1:\(port)/run/podman/podman.sock","Identity":"/path/key"}]
                """.utf8)
            default:
                #expect(!wrongEndpoint)
                #expect(arguments == ["--connection", "selected-root", "info", "--format", "json"])
                return Data(#"{"host":{"security":{"rootless":true}}}"#.utf8)
            }
        })
        await #expect(throws: ContainerRuntimeDataError.self) {
            _ = try await runtime.containerRuntime(for: selectedMachine)
        }
    }

    private var selectedMachine: PodmanMachine {
        PodmanMachine(id: "selected", name: "selected", isRunning: true, isDefault: false, connectionName: "selected")
    }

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

        #expect(await recorder.recordedArguments == [["volume", "rm", "--", "oracle-free-data"]])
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
            "--label", "com.gvenzl.OracleFreeApp.managed=true",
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
            "--label", "com.gvenzl.OracleFreeApp.managed=true",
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
