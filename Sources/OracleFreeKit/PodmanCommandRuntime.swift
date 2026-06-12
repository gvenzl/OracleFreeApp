import Foundation

public struct PodmanCommandRuntime: PodmanRuntime {
    public let commandPath: String

    private let commandRunner: @Sendable ([String]) async throws -> Data

    public init(commandPath: String = "podman") {
        self.commandPath = commandPath
        self.commandRunner = { arguments in
            try await Self.runPodmanCommand(commandPath: commandPath, arguments: arguments)
        }
    }

    public init(commandRunner: @escaping @Sendable ([String]) async throws -> Data) {
        self.commandPath = "<custom>"
        self.commandRunner = commandRunner
    }

    public func discoverMachines() async throws -> [PodmanMachine] {
        let machineRecords: [PodmanMachineRecord]

        do {
            OracleDebugLogger.shared.log("Podman machine discovery requested")
            let data = try await commandRunner(["machine", "list", "--format", "json"])
            machineRecords = try Self.decodeMachineRecords(from: data)
        } catch let failure as ContainerRuntimeCommandFailure where failure.operation == .listMachines {
            guard
                Self.isTimeoutFailure(failure),
                let data = Self.completeMachineListJSONData(from: failure.output),
                let records = try? Self.decodeMachineRecords(from: data)
            else {
                OracleDebugLogger.shared.log("Podman machine discovery failed", metadata: [
                    "error": failure.localizedDescription,
                    "output": failure.output
                ])
                throw failure
            }

            OracleDebugLogger.shared.log("Podman machine discovery used complete JSON from timed-out output", metadata: [
                "machineCount": String(records.count)
            ])
            machineRecords = records
        }

        let machines = machineRecords.map {
            PodmanMachine(
                id: $0.name,
                name: $0.name,
                isRunning: $0.running,
                isDefault: $0.defaultMachine,
                connectionName: $0.connectionName ?? $0.name
            )
        }
        OracleDebugLogger.shared.log("Podman machine discovery decoded machines", metadata: [
            "machineCount": String(machines.count),
            "machines": machines.map { "\($0.name):running=\($0.isRunning):default=\($0.isDefault)" }.joined(separator: ",")
        ])
        return machines
    }

    public func startMachine(named name: String) async throws {
        OracleDebugLogger.shared.log("Podman machine start requested", metadata: [
            "machineName": name
        ])
        _ = try await commandRunner(["machine", "start", name])
    }

    public func listContainers() async throws -> [ContainerSummary] {
        let data = try await commandRunner(["ps", "--all", "--format", "json"])
        let containers: [PodmanContainerRecord]

        do {
            containers = try JSONDecoder().decode([PodmanContainerRecord].self, from: data)
        } catch {
            OracleDebugLogger.shared.log("Podman container list JSON decode failed", metadata: [
                "output": String(decoding: data, as: UTF8.self),
                "error": error.localizedDescription
            ])
            throw ContainerRuntimeDataError.invalidRuntimeJSON(context: "Podman container list")
        }

        let summaries = containers.map {
            ContainerSummary(
                id: $0.id,
                name: $0.names.first ?? $0.id,
                image: $0.image,
                state: $0.state,
                status: $0.status
            )
        }
        OracleDebugLogger.shared.log("Podman container list decoded containers", metadata: [
            "containerCount": String(summaries.count),
            "containers": summaries.map { "\($0.name):state=\($0.state):status=\($0.status)" }.joined(separator: ",")
        ])
        return summaries
    }

    public func createContainer(configuration: OracleContainerConfiguration) async throws {
        var arguments = [
            "run",
            "--detach",
            "--name", configuration.containerName,
            "--publish", "\(configuration.hostPort):\(configuration.databasePort)"
        ]

        let volumeName = configuration.volumeName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !volumeName.isEmpty {
            arguments += ["--volume", "\(volumeName):/opt/oracle/oradata"]
        }

        arguments += [
            "--health-cmd", configuration.healthCheck.command,
            "--health-interval", configuration.healthCheck.interval,
            "--health-timeout", configuration.healthCheck.timeout,
            "--health-retries", "\(configuration.healthCheck.retries)"
        ]

        for environmentVariable in configuration.environmentVariables {
            arguments += ["-e", environmentVariable.assignment]
        }

        arguments.append(configuration.image)

        OracleDebugLogger.shared.log("Podman create container arguments prepared", metadata: [
            "containerName": configuration.containerName,
            "image": configuration.image,
            "hostPort": String(configuration.hostPort),
            "databasePort": String(configuration.databasePort),
            "volumeName": volumeName.isEmpty ? "<empty>" : volumeName,
            "environmentVariableCount": String(configuration.environmentVariables.count),
            "arguments": arguments.joined(separator: " ")
        ])
        _ = try await commandRunner(arguments)
    }

    public func startContainer(named name: String) async throws {
        _ = try await commandRunner(["start", name])
    }

    public func stopContainer(named name: String) async throws {
        _ = try await commandRunner(["stop", name])
    }

    public func deleteContainer(named name: String) async throws {
        _ = try await commandRunner(["rm", "--force", name])
    }

    public func deleteVolume(named name: String) async throws {
        _ = try await commandRunner(["volume", "rm", "--force", name])
    }

    public func containerLogs(named name: String) async throws -> String {
        let data = try await commandRunner(["logs", "--tail", "120", name])
        return String(decoding: data, as: UTF8.self)
    }

    public static func runPodmanCommand(arguments: [String]) async throws -> Data {
        try await runPodmanCommand(commandPath: "podman", arguments: arguments)
    }

    public static func runPodmanCommand(
        commandPath: String,
        arguments: [String],
        timeoutNanoseconds: UInt64? = nil
    ) async throws -> Data {
        try await ContainerRuntimeProcessRunner.runCommand(
            commandPath: commandPath,
            runtimeName: "Podman",
            arguments: arguments,
            timeoutNanoseconds: timeoutNanoseconds
        )
    }

    private static func decodeMachineRecords(from data: Data) throws -> [PodmanMachineRecord] {
        do {
            return try JSONDecoder().decode([PodmanMachineRecord].self, from: data)
        } catch {
            throw ContainerRuntimeDataError.invalidRuntimeJSON(context: "Podman machine list")
        }
    }

    private static func isTimeoutFailure(_ failure: ContainerRuntimeCommandFailure) -> Bool {
        let normalizedMessage = failure.message.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalizedMessage.contains("timed out") || normalizedMessage.contains("timeout")
    }

    private static func completeMachineListJSONData(from output: String) -> Data? {
        guard let startIndex = output.firstIndex(of: "[") else {
            return nil
        }

        var depth = 0
        var isInsideString = false
        var isEscapingCharacter = false
        var currentIndex = startIndex

        while currentIndex < output.endIndex {
            let character = output[currentIndex]

            if isInsideString {
                if isEscapingCharacter {
                    isEscapingCharacter = false
                } else if character == "\\" {
                    isEscapingCharacter = true
                } else if character == "\"" {
                    isInsideString = false
                }
            } else if character == "\"" {
                isInsideString = true
            } else if character == "[" {
                depth += 1
            } else if character == "]" {
                depth -= 1
                if depth == 0 {
                    let endIndex = output.index(after: currentIndex)
                    return Data(output[startIndex..<endIndex].utf8)
                }
            }

            currentIndex = output.index(after: currentIndex)
        }

        return nil
    }
}

private struct PodmanMachineRecord: Decodable {
    let name: String
    let running: Bool
    let defaultMachine: Bool
    let connectionName: String?

    enum CodingKeys: String, CodingKey {
        case name = "Name"
        case running = "Running"
        case defaultMachine = "Default"
        case connectionName = "ConnectionName"
    }
}

private struct PodmanContainerRecord: Decodable {
    let id: String
    let names: [String]
    let image: String
    let state: String
    let status: String

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case names = "Names"
        case image = "Image"
        case state = "State"
        case status = "Status"
    }
}
