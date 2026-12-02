public protocol ContainerRuntime: Sendable {
    func validateAvailability() async throws
    func listContainers() async throws -> [ContainerSummary]
    func inspectContainer(named name: String) async throws -> ContainerInspection?
    func findManagedContainers() async throws -> [ContainerInspection]
    func createContainer(configuration: OracleContainerConfiguration) async throws
    func startContainer(named name: String) async throws
    func stopContainer(named name: String) async throws
    func deleteContainer(named name: String) async throws
    func deleteVolume(named name: String) async throws
    func containerLogs(named name: String) async throws -> String
}

public extension ContainerRuntime {
    func validateAvailability() async throws {}

    func inspectContainer(named name: String) async throws -> ContainerInspection? {
        throw ContainerRuntimeDataError.inspectionUnsupported
    }

    func findManagedContainers() async throws -> [ContainerInspection] { [] }
}
