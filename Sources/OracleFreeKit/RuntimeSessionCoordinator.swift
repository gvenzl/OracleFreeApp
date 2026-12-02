import Foundation
import Observation

@MainActor
@Observable
public final class RuntimeSessionCoordinator {
    public let machineSelection = MachineSelectionViewModel()
    public private(set) var activationError: String?
    public private(set) var commandFailureAlert: RuntimeCommandFailureAlert?
    public var settings: OracleContainerSettings {
        didSet { activeInstance?.containerSettings = settings }
    }

    private let factory: any ContainerRuntimeFactory
    private var activeInstance: OracleInstanceViewModel?
    private var runtimeKind: ContainerRuntimeKind?
    private var podman: (any PodmanRuntime)?
    private var podmanMachine: PodmanMachine?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var activation: Task<Void, Never>?
    @ObservationIgnored private var discovery: Task<Void, Never>?
    @ObservationIgnored private var settlingInstance: OracleInstanceViewModel?
    @ObservationIgnored private var pendingInstance: OracleInstanceViewModel?

    public init(
        factory: any ContainerRuntimeFactory = DefaultContainerRuntimeFactory(),
        settings: OracleContainerSettings
    ) {
        self.factory = factory
        self.settings = settings
    }

    public var instance: OracleInstanceViewModel? {
        if runtimeKind == .podman {
            guard case let .selected(machine) = machineSelection.status,
                  machine == podmanMachine else { return nil }
        }
        return activeInstance
    }

    public var canChangeRuntime: Bool {
        if case .starting = machineSelection.status { return false }
        return instance?.isMutating != true
    }

    @discardableResult
    public func selectRuntime(
        _ kind: ContainerRuntimeKind?,
        executablePaths: ContainerRuntimeExecutablePaths
    ) -> Task<Void, Never>? {
        deactivateInstance()
        discovery?.cancel()
        discovery = nil
        machineSelection.reset()
        podmanMachine = nil
        podman = nil
        runtimeKind = kind
        guard let kind else { return nil }

        let backend = factory.makeRuntime(for: kind, executablePaths: executablePaths)
        if kind == .podman {
            guard let podman = backend as? any PodmanRuntime else {
                activationError = "Podman machine management is unavailable."
                return nil
            }
            self.podman = podman
            machineSelection.configure(runtime: podman)
            let selection = machineSelection
            discovery = Task { await selection.loadMachines() }
            return discovery
        } else {
            activate { backend }
            return activation
        }
    }

    @discardableResult
    public func updateMachineSession() -> Task<Void, Never>? {
        guard let podman, runtimeKind == .podman else { return nil }
        guard case let .selected(machine) = machineSelection.status else {
            if podmanMachine != nil {
                deactivateInstance()
                podmanMachine = nil
            }
            return nil
        }
        guard machine != podmanMachine else { return nil }
        deactivateInstance()
        podmanMachine = machine
        activate { try await podman.containerRuntime(for: machine) }
        return activation
    }

    public func clearCommandFailureAlert() {
        commandFailureAlert = nil
    }

    public func stopBeforeTermination() async {
        discovery?.cancel()
        activation?.cancel()
        pendingInstance?.invalidate()
        await settlingInstance?.waitForMutation()
        guard let instance else { return }
        await instance.waitForMutation()
        await instance.stopInstanceBeforeTermination()
    }

    private func deactivateInstance() {
        generation += 1
        activation?.cancel()
        activation = nil
        pendingInstance?.invalidate()
        pendingInstance = nil
        activationError = nil
        commandFailureAlert = nil
        if let runtimeKind {
            OracleDebugLogger.shared.log("Runtime session deactivated", metadata: [
                "runtime": runtimeKind.displayName,
                "generation": String(generation)
            ])
        }
        if let activeInstance {
            activeInstance.invalidate()
            settlingInstance = activeInstance
        }
        activeInstance = nil
    }

    private func activate(_ makeBackend: @escaping @MainActor () async throws -> any ContainerRuntime) {
        let activationGeneration = generation
        activation = Task { [weak self] in
            guard let self else { return }
            await settlingInstance?.waitForMutation()
            guard isCurrentActivation(activationGeneration) else { return }
            settlingInstance = nil
            do {
                let backend = try await makeBackend()
                try await backend.validateAvailability()
                guard isCurrentActivation(activationGeneration) else { return }
                let candidate = OracleInstanceViewModel(
                    service: OracleInstanceService(runtime: backend),
                    containerSettings: settings
                )
                pendingInstance = candidate
                await candidate.loadStatus()
                guard isCurrentActivation(activationGeneration) else {
                    candidate.invalidate()
                    return
                }
                pendingInstance = nil
                candidate.containerSettings = settings
                activeInstance = candidate
                OracleDebugLogger.shared.log("Runtime session activated", metadata: [
                    "runtime": runtimeKind?.displayName ?? "None",
                    "generation": String(activationGeneration)
                ])
            } catch {
                guard isCurrentActivation(activationGeneration) else { return }
                activationError = error.localizedDescription
                if let failure = error as? ContainerRuntimeCommandFailure {
                    commandFailureAlert = RuntimeCommandFailureAlert(failure: failure)
                }
                OracleDebugLogger.shared.log("Runtime activation failed", metadata: [
                    "runtime": runtimeKind?.displayName ?? "None",
                    "errorType": String(describing: type(of: error))
                ])
            }
        }
    }

    private func isCurrentActivation(_ activationGeneration: Int) -> Bool {
        guard activationGeneration == generation, !Task.isCancelled else {
            OracleDebugLogger.shared.log("Discarded runtime activation", metadata: [
                "generation": String(activationGeneration),
                "currentGeneration": String(generation)
            ])
            return false
        }
        return true
    }
}
