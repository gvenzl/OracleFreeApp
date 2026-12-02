public protocol PodmanRuntime: ContainerRuntime, Sendable {
    func discoverMachines() async throws -> [PodmanMachine]
    func startMachine(named name: String) async throws
    func containerRuntime(for machine: PodmanMachine) async throws -> any ContainerRuntime
}

public extension PodmanRuntime {
    func containerRuntime(for machine: PodmanMachine) async throws -> any ContainerRuntime {
        throw ContainerRuntimeDataError.podmanConnectionUnverified(machine: machine.name)
    }
}
