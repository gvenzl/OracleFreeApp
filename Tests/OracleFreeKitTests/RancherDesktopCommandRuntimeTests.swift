import Foundation
import Testing
@testable import OracleFreeKit

struct RancherDesktopCommandRuntimeTests {
    @Test(arguments: ["containerd", "moby", "docker"]) func rancherDesktopChecksTheActiveEngine(engine: String) async throws {
        let recorder = CommandRecorder()
        let runtime = RancherDesktopCommandRuntime(commandRunner: recorder.recordingRunner, settingsRunner: { arguments in
            #expect(arguments == ["list-settings"])
            return Data("""
            {"containerEngine":{"name":"\(engine)"}}
            """.utf8)
        })
        if engine == "containerd" {
            try await runtime.validateAvailability()
            #expect(await recorder.recordedArguments == [["info"]])
        } else {
            do {
                try await runtime.validateAvailability()
                Issue.record("Expected a containerd requirement")
            } catch {
                #expect(error.localizedDescription.contains("containerd"))
            }
            #expect(await recorder.recordedArguments.isEmpty)
        }
    }

    @Test func rancherDesktopListsWithoutDockerStateFieldAndDoesNotInventHealth() async throws {
        let runtime = RancherDesktopCommandRuntime(commandRunner: { arguments in
            if arguments.first == "ps" {
                return Data(#"{"ID":"id","Names":"oracle-free","Image":"ghcr.io/gvenzl/oracle-free","Status":"Up 5 seconds"}"#.utf8)
            }
            #expect(arguments == ["container", "inspect", "--", "oracle-free"])
            return Data(#"[{"Id":"full-id","Name":"oracle-free","Image":"ghcr.io/gvenzl/oracle-free","State":{"Status":"running"},"Config":{"Labels":{}}}]"#.utf8)
        })
        #expect(try await runtime.listContainers().first?.state == "running")
        let inspection = try #require(try await runtime.inspectContainer(named: "oracle-free"))
        #expect(inspection.summary.state == "running")
        #expect(inspection.health == nil)
    }

    @Test func rancherDesktopTreatsOnlyAnExplicitMissingContainerAsAbsent() async throws {
        let runtime = RancherDesktopCommandRuntime(commandRunner: { arguments in
            let name = arguments.last ?? ""
            let message = name == "missing"
                ? #"time="2026-12-01T00:00:00Z" level=fatal msg="1 errors:\nno such container: missing""#
                : "failed to dial containerd: connection refused"
            throw ContainerRuntimeCommandFailure(runtimeName: "Rancher Desktop", operation: .inspectContainer, message: message)
        })
        #expect(try await runtime.inspectContainer(named: "missing") == nil)
        await #expect(throws: ContainerRuntimeCommandFailure.self) {
            _ = try await runtime.inspectContainer(named: "oracle-free")
        }
    }

    @Test func rancherDesktopRuntimeUsesDockerCompatibleContainerCommands() async throws {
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
        let runtime = RancherDesktopCommandRuntime(commandRunner: recorder.recordingRunner)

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

    @Test func rancherDesktopRuntimeLoadsContainerLogs() async throws {
        let runtime = RancherDesktopCommandRuntime(commandRunner: { arguments in
            #expect(arguments == ["logs", "--tail", "120", "oracle-free"])
            return Data("startup logs".utf8)
        })

        let logs = try await runtime.containerLogs(named: "oracle-free")

        #expect(logs == "startup logs")
    }
}

private actor CommandRecorder {
    private(set) var recordedArguments: [[String]] = []

    func recordingRunner(arguments: [String]) async throws -> Data {
        recordedArguments.append(arguments)
        return Data()
    }
}
