import Foundation
import Testing
@testable import OracleFreeKit

struct DockerCommandRuntimeContainerTests {
    @Test func validatedDockerKeepsTheSameTargetAfterTheCurrentContextChanges() async throws {
        let recorder = DockerTargetFixture()
        let runtime: any ContainerRuntime = DockerCommandRuntime(
            commandPath: "docker", cli: .init(runtimeName: "Docker", runner: recorder.run), environment: [:]
        )

        try await runtime.validateAvailability()
        _ = try await runtime.inspectContainer(named: "container-id")
        try await runtime.deleteContainer(named: "container-id")
        await recorder.switchContext(to: "another-daemon")
        try await runtime.validateAvailability()
        try await runtime.deleteVolume(named: "oracle-free-data")

        let calls = await recorder.calls
        #expect(calls.filter { $0 == ["context", "show"] }.count == 1)
        #expect(calls.contains(["--context", "selected-daemon", "info"]))
        #expect(calls.contains(["--context", "selected-daemon", "container", "inspect", "--", "container-id"]))
        #expect(calls.contains(["--context", "selected-daemon", "rm", "--force", "container-id"]))
        #expect(calls.last == ["--context", "selected-daemon", "volume", "rm", "--", "oracle-free-data"])
    }

    @Test(arguments: [
        (["DOCKER_CONTEXT": "team", "DOCKER_HOST": "unix:///temporary/docker.sock"], ["--context", "team"]),
        (["DOCKER_HOST": "unix:///temporary/docker.sock"], ["--host", "unix:///temporary/docker.sock"])
    ])
    func dockerKeepsExplicitEnvironmentTarget(environment: [String: String], expectedPrefix: [String]) async throws {
        let recorder = DockerTargetFixture()
        let runtime = DockerCommandRuntime(
            commandPath: "docker", cli: .init(runtimeName: "Docker", runner: recorder.run), environment: environment
        )

        try await runtime.validateAvailability()
        try await runtime.deleteVolume(named: "oracle-free-data")

        #expect(await recorder.calls == [
            expectedPrefix + ["info"],
            expectedPrefix + ["volume", "rm", "--", "oracle-free-data"]
        ])
    }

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

    @Test func dockerInspectUsesObservedBindingsMountAndExactOwnershipLabel() async throws {
        let runtime = DockerCommandRuntime(commandRunner: { arguments in
            #expect(arguments == ["container", "inspect", "--", "oracle-free"])
            return Data("""
            [{"Id":"full-id","Name":"/oracle-free","Image":"sha256:abc",
              "Config":{"Image":"ghcr.io/gvenzl/oracle-free","Labels":{"com.gvenzl.OracleFreeApp.managed":"true"},
                        "Env":["SECRET=private","ORACLE_PASSWORD=example password"]},
              "State":{"Status":"exited","Health":{"Status":"unhealthy"}},
              "NetworkSettings":{"Ports":{"1521/tcp":null}},
              "HostConfig":{"PortBindings":{"1521/tcp":[{"HostPort":"19521"}]}},
              "Mounts":[{"Type":"volume","Name":"other","Destination":"/other"},
                        {"Type":"volume","Name":"observed-data","Destination":"/opt/oracle/oradata"}]}]
            """.utf8)
        })
        let inspection = try #require(try await runtime.inspectContainer(named: "oracle-free"))
        #expect(inspection.summary.id == "full-id")
        #expect(inspection.summary.name == "oracle-free")
        #expect(inspection.summary.image == "ghcr.io/gvenzl/oracle-free")
        #expect(inspection.hostPort == 19521)
        #expect(inspection.volumeName == "observed-data")
        #expect(inspection.health == "unhealthy")
        #expect(inspection.configuredPassword == "example password")
        #expect(inspection.isAppManaged)
    }

    @Test func dockerInspectRejectsUnrelatedNamesAndDoesNotInferOwnershipOrVolume() async throws {
        let runtime = DockerCommandRuntime(commandRunner: { _ in
            Data("""
            [{"Id":"other-id","Name":"/other","Image":"busybox","State":{"Status":"running"},
              "Config":{"Labels":{"com.gvenzl.OracleFreeApp.managed":"TRUE"},"Env":["ORACLE_PASSWORD=unowned"]},
              "Mounts":[{"Type":"bind","Name":"not-a-volume","Destination":"/opt/oracle/oradata"}]}]
            """.utf8)
        })
        let inspection = try #require(try await runtime.inspectContainer(named: "other"))
        #expect(!inspection.isAppManaged)
        #expect(inspection.volumeName == nil)
        #expect(inspection.health == nil)
        #expect(inspection.configuredPassword == nil)
        #expect(try await runtime.inspectContainer(named: "oracle-free") == nil)
    }

    @Test func dockerFindsManagedContainerByIdRegardlessOfNameAndRechecksOwnership() async throws {
        let runtime = DockerCommandRuntime(commandRunner: { arguments in
            switch arguments {
            case ["ps", "--all", "--filter", "label=com.gvenzl.OracleFreeApp.managed=true", "--quiet", "--no-trunc"]:
                return Data("managed-id\nunrelated-id\n".utf8)
            case ["container", "inspect", "--", "managed-id"]:
                return Data(#"[{"Id":"managed-id","Name":"/previous-configuration","State":{"Status":"exited"},"Config":{"Labels":{"com.gvenzl.OracleFreeApp.managed":"true"}}}]"#.utf8)
            case ["container", "inspect", "--", "unrelated-id"]:
                return Data(#"[{"Id":"unrelated-id","Name":"/unrelated","State":{"Status":"running"},"Config":{"Labels":{"com.gvenzl.OracleFreeApp.managed":"false"}}}]"#.utf8)
            default:
                Issue.record("Unexpected discovery command")
                return Data()
            }
        })
        let inspections = try await runtime.findManagedContainers()
        #expect(inspections.map(\.summary.id) == ["managed-id"])
        #expect(inspections.map(\.summary.name) == ["previous-configuration"])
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
            "--label", "com.gvenzl.OracleFreeApp.managed=true",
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
            "--label", "com.gvenzl.OracleFreeApp.managed=true",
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

        #expect(await recorder.recordedArguments == [["volume", "rm", "--", "oracle-free-data"]])
    }

    @Test func dockerRuntimeLoadsContainerLogs() async throws {
        let runtime = DockerCommandRuntime(commandRunner: { arguments in
            #expect(arguments == ["logs", "--tail", "120", "oracle-free"])
            return Data("startup logs".utf8)
        })

        let logs = try await runtime.containerLogs(named: "oracle-free")

        #expect(logs == "startup logs")
    }

}

private actor DockerTargetFixture {
    private var context = "selected-daemon"
    private(set) var calls: [[String]] = []

    func switchContext(to context: String) {
        self.context = context
    }

    func run(
        operation: ContainerRuntimeOperation, arguments: [String]
    ) async throws -> ContainerRuntimeCommandResult {
        calls.append(arguments)
        let output = switch arguments {
        case ["context", "show"]: "\(context)\n"
        default: operation == .inspectContainer ? "[]" : ""
        }
        return .init(stdout: Data(output.utf8), stderr: Data(), termination: .exited(0))
    }
}

private actor CommandRecorder {
    private(set) var recordedArguments: [[String]] = []

    func recordingRunner(arguments: [String]) async throws -> Data {
        recordedArguments.append(arguments)
        return Data()
    }
}
