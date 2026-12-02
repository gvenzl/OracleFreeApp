import Foundation

public struct RancherDesktopCommandRuntime: ContainerRuntime {
    public let commandPath: String
    public let settingsCommandPath: String

    private let dockerCompatibleRuntime: DockerCommandRuntime
    private let cli: ContainerRuntimeCLI
    private let settingsCLI: ContainerRuntimeCLI

    public init(commandPath: String = "nerdctl", settingsCommandPath: String = "rdctl") {
        self.init(
            commandPath: commandPath, settingsCommandPath: settingsCommandPath,
            cli: .init(commandPath: commandPath, runtimeName: "Rancher Desktop"),
            settingsCLI: .init(commandPath: settingsCommandPath, runtimeName: "Rancher Desktop")
        )
    }

    public init(
        commandRunner: @escaping @Sendable ([String]) async throws -> Data,
        settingsRunner: (@Sendable ([String]) async throws -> Data)? = nil
    ) {
        self.init(
            commandPath: "<custom>", settingsCommandPath: "<custom>",
            cli: .init(runtimeName: "Rancher Desktop", runner: commandRunner),
            settingsCLI: .init(runtimeName: "Rancher Desktop", runner: settingsRunner ?? commandRunner)
        )
    }

    private init(
        commandPath: String, settingsCommandPath: String, cli: ContainerRuntimeCLI, settingsCLI: ContainerRuntimeCLI
    ) {
        self.commandPath = commandPath
        self.settingsCommandPath = settingsCommandPath
        self.cli = cli
        self.settingsCLI = settingsCLI
        dockerCompatibleRuntime = DockerCommandRuntime(commandPath: commandPath, cli: cli, isNerdctl: true)
    }

    public func validateAvailability() async throws {
        let settings = try await settingsCLI.json(
            RancherSettings.self, .validateAvailability, ["list-settings"], context: "active Rancher Desktop settings"
        )
        guard settings.containerEngine.name == "containerd" else {
            throw ContainerRuntimeDataError.rancherDesktopRequiresContainerd
        }
        _ = try await cli.output(.validateAvailability, ["info"])
    }

    public func listContainers() async throws -> [ContainerSummary] {
        try await dockerCompatibleRuntime.listContainers()
    }

    public func inspectContainer(named name: String) async throws -> ContainerInspection? {
        try await dockerCompatibleRuntime.inspectContainer(named: name)
    }

    public func findManagedContainers() async throws -> [ContainerInspection] {
        try await dockerCompatibleRuntime.findManagedContainers()
    }

    public func createContainer(configuration: OracleContainerConfiguration) async throws {
        try await dockerCompatibleRuntime.createContainer(configuration: configuration)
    }

    public func startContainer(named name: String) async throws {
        try await dockerCompatibleRuntime.startContainer(named: name)
    }

    public func stopContainer(named name: String) async throws {
        try await dockerCompatibleRuntime.stopContainer(named: name)
    }

    public func deleteContainer(named name: String) async throws {
        try await dockerCompatibleRuntime.deleteContainer(named: name)
    }

    public func deleteVolume(named name: String) async throws {
        try await dockerCompatibleRuntime.deleteVolume(named: name)
    }

    public func containerLogs(named name: String) async throws -> String {
        try await dockerCompatibleRuntime.containerLogs(named: name)
    }
}

private struct RancherSettings: Decodable {
    struct Engine: Decodable { let name: String }
    let containerEngine: Engine
}
