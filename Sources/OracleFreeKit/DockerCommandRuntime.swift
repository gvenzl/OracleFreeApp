import Foundation

public struct DockerCommandRuntime: ContainerRuntime {
    public let commandPath: String

    private let commandRunner: @Sendable ([String]) async throws -> Data

    public init(commandName: String = "docker", runtimeName: String = "Docker") {
        self.init(commandPath: commandName, runtimeName: runtimeName)
    }

    public init(commandPath: String, runtimeName: String = "Docker") {
        self.commandPath = commandPath
        self.commandRunner = { arguments in
            try await Self.runCommand(commandPath: commandPath, runtimeName: runtimeName, arguments: arguments)
        }
    }

    public init(commandRunner: @escaping @Sendable ([String]) async throws -> Data) {
        self.commandPath = "<custom>"
        self.commandRunner = commandRunner
    }

    public func listContainers() async throws -> [ContainerSummary] {
        let data = try await commandRunner(["ps", "--all", "--format", "json"])
        let output = String(decoding: data, as: UTF8.self)
        let records: [DockerContainerRecord]

        do {
            records = try output
                .split(whereSeparator: \.isNewline)
                .map { line in
                    try JSONDecoder().decode(DockerContainerRecord.self, from: Data(line.utf8))
                }
        } catch {
            OracleDebugLogger.shared.log("Docker-compatible container list JSON decode failed", metadata: [
                "runtimeCommand": commandPath,
                "output": output,
                "error": error.localizedDescription
            ])
            throw ContainerRuntimeDataError.invalidRuntimeJSON(context: "Docker container list")
        }

        let summaries = records.map {
            ContainerSummary(
                id: $0.id,
                name: $0.names,
                image: $0.image,
                state: $0.state,
                status: $0.status
            )
        }
        OracleDebugLogger.shared.log("Docker-compatible container list decoded containers", metadata: [
            "runtimeCommand": commandPath,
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

        OracleDebugLogger.shared.log("Docker-compatible create container arguments prepared", metadata: [
            "runtimeCommand": commandPath,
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

    public static func runDockerCommand(arguments: [String]) async throws -> Data {
        try await runCommand(commandPath: "docker", runtimeName: "Docker", arguments: arguments)
    }

    public static func runCommand(
        commandPath: String,
        runtimeName: String = "Docker",
        arguments: [String],
        timeoutNanoseconds: UInt64? = nil
    ) async throws -> Data {
        try await ContainerRuntimeProcessRunner.runCommand(
            commandPath: commandPath,
            runtimeName: runtimeName,
            arguments: arguments,
            timeoutNanoseconds: timeoutNanoseconds
        )
    }
}

private struct DockerContainerRecord: Decodable {
    let id: String
    let names: String
    let image: String
    let state: String
    let status: String

    enum CodingKeys: String, CodingKey {
        case id = "ID"
        case names = "Names"
        case image = "Image"
        case state = "State"
        case status = "Status"
    }
}
