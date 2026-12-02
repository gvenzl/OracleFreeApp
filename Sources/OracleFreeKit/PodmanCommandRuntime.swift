import Foundation

public struct PodmanCommandRuntime: PodmanRuntime {
    public let commandPath: String

    private let cli: ContainerRuntimeCLI
    private let containerCLI: ContainerRuntimeCLI

    public init(commandPath: String = "podman") {
        let cli = ContainerRuntimeCLI(commandPath: commandPath, runtimeName: "Podman")
        self.init(commandPath: commandPath, cli: cli, containerCLI: ContainerRuntimeCLI(runtimeName: "Podman") { _, _ in
            throw ContainerRuntimeDataError.podmanMachineRequired
        })
    }

    public init(commandRunner: @escaping @Sendable ([String]) async throws -> Data) {
        let cli = ContainerRuntimeCLI(runtimeName: "Podman", runner: commandRunner)
        self.init(commandPath: "<custom>", cli: cli, containerCLI: cli)
    }

    init(resultRunner: @escaping ContainerRuntimeCLI.Runner) {
        let cli = ContainerRuntimeCLI(runtimeName: "Podman", runner: resultRunner)
        self.init(commandPath: "<custom>", cli: cli, containerCLI: cli)
    }

    private init(commandPath: String, cli: ContainerRuntimeCLI, containerCLI: ContainerRuntimeCLI) {
        self.commandPath = commandPath
        self.cli = cli
        self.containerCLI = containerCLI
    }

    public func discoverMachines() async throws -> [PodmanMachine] {
        let records = try await cli.json(
            [PodmanMachineRecord].self, .listMachines, ["machine", "list", "--format", "json"],
            context: "Podman machine list"
        )
        return records.map {
            PodmanMachine(
                id: $0.name, name: $0.name, isRunning: $0.running, isDefault: $0.isDefault,
                connectionName: $0.connectionName ?? $0.name
            )
        }
    }

    public func startMachine(named name: String) async throws {
        _ = try await cli.output(.startMachine, ["machine", "start", name])
    }

    public func containerRuntime(for machine: PodmanMachine) async throws -> any ContainerRuntime {
        let failure = ContainerRuntimeDataError.podmanConnectionUnverified(machine: machine.name)
        let records = try await cli.json(
            [PodmanMachineInspection].self, .inspectMachine, ["machine", "inspect", machine.name],
            context: "selected Podman machine"
        )
        guard records.count == 1, let record = records.first, record.name == machine.name else { throw failure }

        let connections = try await cli.json(
            [PodmanConnectionRecord].self, .listConnections, ["system", "connection", "list", "--format", "json"],
            context: "Podman connection list"
        )
        let matches = connections.filter { $0.matches(record) }
        let standardName = record.rootful ? "\(record.name)-root" : record.name
        let standardConnections = matches.filter { $0.name == standardName }
        guard let connection = (matches.count == 1 ? matches.first : nil)
                ?? (standardConnections.count == 1 ? standardConnections.first : nil),
              connections.filter({ $0.name == connection.name }).count == 1 else {
            throw failure
        }

        let scopedCLI = cli.prefixing(["--connection", connection.name])
        let info = try await scopedCLI.json(
            PodmanBackendInfo.self, .validateAvailability, ["info", "--format", "json"],
            context: "selected Podman backend"
        )
        guard info.host.security.rootless != record.rootful else { throw failure }
        OracleDebugLogger.shared.log("Verified Podman machine connection", metadata: [
            "machine": machine.name, "connection": connection.name,
            "context": record.rootful ? "rootful" : "rootless"
        ])
        return PodmanCommandRuntime(commandPath: commandPath, cli: cli, containerCLI: scopedCLI)
    }

    public func listContainers() async throws -> [ContainerSummary] {
        let records = try await containerCLI.json(
            [PodmanContainerRecord].self, .listContainers, ["ps", "--all", "--format", "json"],
            context: "Podman container list"
        )
        return records.map {
            ContainerSummary(id: $0.id, name: $0.names.first ?? $0.id, image: $0.image, state: $0.state, status: $0.status)
        }
    }

    private var containers: RuntimeContainerCommands { RuntimeContainerCommands(cli: containerCLI) }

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

private struct PodmanMachineRecord: Decodable {
    let name: String
    let running: Bool
    let isDefault: Bool
    let connectionName: String?

    enum CodingKeys: String, CodingKey {
        case name = "Name"
        case running = "Running"
        case isDefault = "Default"
        case connectionName = "ConnectionName"
    }
}

private struct PodmanMachineInspection: Decodable {
    struct SSH: Decodable {
        let port: Int
        let remoteUsername: String
        let identityPath: String

        enum CodingKeys: String, CodingKey {
            case port = "Port"
            case remoteUsername = "RemoteUsername"
            case identityPath = "IdentityPath"
        }
    }

    let name: String
    let rootful: Bool
    let ssh: SSH

    enum CodingKeys: String, CodingKey {
        case name = "Name"
        case rootful = "Rootful"
        case ssh = "SSHConfig"
    }
}

private struct PodmanConnectionRecord: Decodable {
    let name: String
    let uri: String
    let identity: String?
    let isMachine: Bool?

    enum CodingKeys: String, CodingKey {
        case name = "Name"
        case uri = "URI"
        case identity = "Identity"
        case isMachine = "IsMachine"
    }

    func matches(_ machine: PodmanMachineInspection) -> Bool {
        guard !name.isEmpty, isMachine != false,
              let uri = URLComponents(string: uri), uri.scheme == "ssh",
              let host = uri.host?.lowercased(), ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host),
              uri.port == machine.ssh.port,
              let identity, !identity.isEmpty, !machine.ssh.identityPath.isEmpty,
              URL(fileURLWithPath: identity).standardizedFileURL ==
                URL(fileURLWithPath: machine.ssh.identityPath).standardizedFileURL else {
            return false
        }
        if machine.rootful {
            return uri.user == "root" && uri.path == "/run/podman/podman.sock"
        }
        let components = uri.path.split(separator: "/", omittingEmptySubsequences: false)
        return uri.user == machine.ssh.remoteUsername && uri.user != "root"
            && components.count == 6 && components[0].isEmpty
            && components[1] == "run" && components[2] == "user" && (Int(components[3]) ?? 0) > 0
            && components[4] == "podman" && components[5] == "podman.sock"
    }
}

private struct PodmanBackendInfo: Decodable {
    struct Host: Decodable {
        struct Security: Decodable { let rootless: Bool }
        let security: Security
    }

    let host: Host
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
