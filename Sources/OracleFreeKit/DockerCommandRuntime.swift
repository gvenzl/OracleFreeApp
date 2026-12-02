import Foundation

public struct DockerCommandRuntime: ContainerRuntime {
    public let commandPath: String

    private let containers: RuntimeContainerCommands
    private let isNerdctl: Bool

    public init(commandName: String = "docker", runtimeName: String = "Docker") {
        self.init(commandPath: commandName, runtimeName: runtimeName)
    }

    public init(commandPath: String, runtimeName: String = "Docker") {
        self.init(commandPath: commandPath, cli: .init(commandPath: commandPath, runtimeName: runtimeName))
    }

    public init(commandRunner: @escaping @Sendable ([String]) async throws -> Data) {
        self.init(commandPath: "<custom>", cli: .init(runtimeName: "Docker", runner: commandRunner), environment: nil)
    }

    init(
        commandPath: String,
        cli: ContainerRuntimeCLI,
        isNerdctl: Bool = false,
        environment: [String: String]? = ProcessInfo.processInfo.environment
    ) {
        self.commandPath = commandPath
        self.isNerdctl = isNerdctl
        if !isNerdctl, let environment {
            let target = DockerTargetBinding(cli: cli, environment: environment)
            self.containers = RuntimeContainerCommands(
                cli: ContainerRuntimeCLI(runtimeName: cli.runtimeName) { operation, arguments in
                    let prefix = try await target.argumentPrefix()
                    return try await cli.run(operation, prefix + arguments)
                }
            )
        } else {
            self.containers = RuntimeContainerCommands(cli: cli)
        }
    }

    public func validateAvailability() async throws {
        _ = try await containers.cli.output(.validateAvailability, ["info"])
    }

    public func listContainers() async throws -> [ContainerSummary] {
        let cli = containers.cli
        let output = try await cli.output(.listContainers, ["ps", "--all", "--format", "json"])
        return try output.split(separator: 0x0A)
            .filter { line in !line.allSatisfy { $0 == 0x20 || $0 == 0x09 || $0 == 0x0D } }
            .map { line in
                let record = try decodeRuntimeJSON(
                    DockerContainerRecord.self, from: Data(line), context: "\(cli.runtimeName) container list"
                )
                let state: String
                if let reportedState = record.state {
                    state = reportedState
                } else if isNerdctl {
                    state = Self.nerdctlState(from: record.status)
                } else {
                    throw ContainerRuntimeDataError.invalidRuntimeJSON(context: "\(cli.runtimeName) container list")
                }
                return .init(id: record.id, name: record.names, image: record.image, state: state, status: record.status)
            }
    }

    private static func nerdctlState(from status: String) -> String {
        if status.contains("(Paused)") { return "paused" }
        switch status.split(separator: " ").first?.lowercased() {
        case "up": return "running"
        case "exited", "stopped": return "exited"
        case "created": return "created"
        case "restarting": return "restarting"
        case "paused": return "paused"
        default: return "unknown"
        }
    }

    public func inspectContainer(named name: String) async throws -> ContainerInspection? {
        try await containers.inspect(named: name)
    }

    public func findManagedContainers() async throws -> [ContainerInspection] {
        try await containers.findManaged()
    }

    public func createContainer(configuration: OracleContainerConfiguration) async throws {
        try await containers.create(configuration: configuration)
    }

    public func startContainer(named name: String) async throws { try await containers.start(named: name) }
    public func stopContainer(named name: String) async throws { try await containers.stop(named: name) }
    public func deleteContainer(named name: String) async throws { try await containers.delete(named: name) }
    public func deleteVolume(named name: String) async throws { try await containers.deleteVolume(named: name) }
    public func containerLogs(named name: String) async throws -> String { try await containers.logs(named: name) }
}

private actor DockerTargetBinding {
    private let cli: ContainerRuntimeCLI
    private var prefix: [String]?

    init(cli: ContainerRuntimeCLI, environment: [String: String]) {
        self.cli = cli
        if let context = environment["DOCKER_CONTEXT"], !context.isEmpty {
            prefix = ["--context", context]
        } else if let host = environment["DOCKER_HOST"], !host.isEmpty {
            prefix = ["--host", host]
        }
    }

    func argumentPrefix() async throws -> [String] {
        if let prefix { return prefix }

        let stdout = try await cli.output(.validateAvailability, ["context", "show"])
        try Task.checkCancellation()
        if let prefix { return prefix }

        let context = String(decoding: stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !context.isEmpty,
              context.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil else {
            throw ContainerRuntimeDataError.invalidDockerContext
        }
        let selectedPrefix = ["--context", context]
        prefix = selectedPrefix
        OracleDebugLogger.shared.log("Bound Docker context", metadata: ["context": context])
        return selectedPrefix
    }
}

private struct DockerContainerRecord: Decodable {
    let id: String
    let names: String
    let image: String
    let state: String?
    let status: String

    enum CodingKeys: String, CodingKey {
        case id = "ID"
        case names = "Names"
        case image = "Image"
        case state = "State"
        case status = "Status"
    }
}
