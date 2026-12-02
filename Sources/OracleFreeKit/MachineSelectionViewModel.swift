import Foundation
import Observation

@MainActor
@Observable
public final class MachineSelectionViewModel {
    public private(set) var status: PodmanMachineStatus
    public private(set) var selectedMachine: PodmanMachine?
    public private(set) var commandFailureAlert: RuntimeCommandFailureAlert?

    private var runtime: (any PodmanRuntime)?
    private var configurationGeneration = 0
    @ObservationIgnored private var machineReadyHandler: (@MainActor @Sendable (PodmanMachine) -> Void)?

    public init(
        runtime: (any PodmanRuntime)? = nil,
        selectedMachine: PodmanMachine? = nil,
        machineReadyHandler: (@MainActor @Sendable (PodmanMachine) -> Void)? = nil
    ) {
        self.runtime = runtime
        self.selectedMachine = selectedMachine
        self.machineReadyHandler = machineReadyHandler
        self.commandFailureAlert = nil
        if let selectedMachine {
            self.status = selectedMachine.isRunning ? .selected(selectedMachine) : .stopped(selectedMachine)
        } else {
            self.status = .loading
        }
    }

    public func configure(
        runtime: any PodmanRuntime,
        machineReadyHandler: (@MainActor @Sendable (PodmanMachine) -> Void)? = nil
    ) {
        configurationGeneration += 1
        self.runtime = runtime
        self.machineReadyHandler = machineReadyHandler
        selectedMachine = nil
        commandFailureAlert = nil
        status = .loading
        OracleDebugLogger.shared.log("Podman machine view model configured", metadata: [
            "generation": String(configurationGeneration)
        ])
    }

    public func reset() {
        configurationGeneration += 1
        runtime = nil
        machineReadyHandler = nil
        selectedMachine = nil
        commandFailureAlert = nil
        status = .loading
        OracleDebugLogger.shared.log("Podman machine view model reset", metadata: [
            "generation": String(configurationGeneration)
        ])
    }

    public func clearCommandFailureAlert() {
        commandFailureAlert = nil
    }

    public func loadMachines() async {
        guard let runtime else {
            status = .failed(message: "Podman runtime is not configured")
            return
        }

        let generation = configurationGeneration
        status = .loading
        OracleDebugLogger.shared.log("Loading Podman machines", metadata: [
            "generation": String(generation)
        ])

        do {
            let machines = try await runtime.discoverMachines()
            guard isCurrentGeneration(generation), !Task.isCancelled else {
                OracleDebugLogger.shared.log("Ignoring stale Podman machine load result", metadata: [
                    "generation": String(generation),
                    "currentGeneration": String(configurationGeneration),
                    "machineCount": String(machines.count)
                ])
                return
            }
            updateStatus(for: machines)
            OracleDebugLogger.shared.log("Loaded Podman machines", metadata: [
                "generation": String(generation),
                "machineCount": String(machines.count),
                "status": String(describing: status)
            ])
        } catch {
            guard isCurrentGeneration(generation), !Task.isCancelled else {
                OracleDebugLogger.shared.log("Ignoring stale Podman machine load failure", metadata: [
                    "generation": String(generation),
                    "currentGeneration": String(configurationGeneration),
                    "errorType": String(describing: type(of: error))
                ])
                return
            }
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            recordCommandFailureIfNeeded(error)
            status = .failed(message: message)
            OracleDebugLogger.shared.log("Failed to load Podman machines", metadata: [
                "generation": String(generation),
                "errorType": String(describing: type(of: error))
            ])
        }
    }

    public func select(_ machine: PodmanMachine) {
        if machine.isRunning {
            markMachineReady(machine)
        } else {
            selectedMachine = machine
            status = .stopped(machine)
        }
    }

    public func startSelectedMachine() async {
        guard let runtime, let selectedMachine else {
            return
        }

        guard case .stopped = status else {
            return
        }

        let generation = configurationGeneration
        status = .starting(selectedMachine)
        OracleDebugLogger.shared.log("Starting Podman machine", metadata: [
            "generation": String(generation),
            "machine": selectedMachine.name
        ])

        do {
            try await runtime.startMachine(named: selectedMachine.name)
            guard isCurrentGeneration(generation), !Task.isCancelled else { return }
            let machines = try await runtime.discoverMachines()
            guard isCurrentGeneration(generation), !Task.isCancelled else {
                OracleDebugLogger.shared.log("Ignoring stale Podman machine start result", metadata: [
                    "generation": String(generation),
                    "currentGeneration": String(configurationGeneration),
                    "machine": selectedMachine.name
                ])
                return
            }
            guard let refreshedMachine = machines.first(where: { $0.id == selectedMachine.id }) else {
                requireMachineSelection(from: machines)
                return
            }
            guard refreshedMachine.isRunning else {
                self.selectedMachine = refreshedMachine
                status = .stopped(refreshedMachine)
                commandFailureAlert = RuntimeCommandFailureAlert(
                    title: "Podman machine did not start",
                    message: "Podman completed the start command, but the machine is still stopped."
                )
                return
            }
            markMachineReady(refreshedMachine)
            OracleDebugLogger.shared.log("Podman machine started", metadata: [
                "generation": String(generation),
                "machine": refreshedMachine.name
            ])
        } catch {
            guard isCurrentGeneration(generation), !Task.isCancelled else {
                OracleDebugLogger.shared.log("Ignoring stale Podman machine start failure", metadata: [
                    "generation": String(generation),
                    "currentGeneration": String(configurationGeneration),
                    "machine": selectedMachine.name,
                    "errorType": String(describing: type(of: error))
                ])
                return
            }
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            recordCommandFailureIfNeeded(error)
            if error is ContainerRuntimeCommandFailure {
                status = .stopped(selectedMachine)
            } else {
                status = .failed(message: message)
            }
            OracleDebugLogger.shared.log("Failed to start Podman machine", metadata: [
                "generation": String(generation),
                "machine": selectedMachine.name,
                "errorType": String(describing: type(of: error))
            ])
        }
    }

    public func refreshSelectedMachineStatus() async {
        guard let runtime, let selectedMachine else {
            return
        }

        guard case .selected = status else {
            return
        }

        let generation = configurationGeneration
        OracleDebugLogger.shared.log("Refreshing selected Podman machine", metadata: [
            "generation": String(generation),
            "machine": selectedMachine.name
        ])

        do {
            let machines = try await runtime.discoverMachines()
            guard isCurrentGeneration(generation), !Task.isCancelled else {
                OracleDebugLogger.shared.log("Ignoring stale Podman machine refresh result", metadata: [
                    "generation": String(generation),
                    "currentGeneration": String(configurationGeneration),
                    "machineCount": String(machines.count)
                ])
                return
            }
            guard let refreshedMachine = machines.first(where: { machine in
                machine.id == selectedMachine.id || machine.name == selectedMachine.name
            }) else {
                requireMachineSelection(from: machines)
                return
            }

            self.selectedMachine = refreshedMachine
            status = refreshedMachine.isRunning ? .selected(refreshedMachine) : .stopped(refreshedMachine)
            OracleDebugLogger.shared.log("Refreshed selected Podman machine", metadata: [
                "generation": String(generation),
                "machine": refreshedMachine.name,
                "isRunning": String(refreshedMachine.isRunning),
                "status": String(describing: status)
            ])
        } catch {
            guard isCurrentGeneration(generation), !Task.isCancelled else {
                OracleDebugLogger.shared.log("Ignoring stale Podman machine refresh failure", metadata: [
                    "generation": String(generation),
                    "currentGeneration": String(configurationGeneration),
                    "errorType": String(describing: type(of: error))
                ])
                return
            }
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            recordCommandFailureIfNeeded(error)
            status = .failed(message: message)
        }
    }

    public func monitorSelectedMachineStatus(intervalNanoseconds: UInt64 = 5_000_000_000) async {
        while !Task.isCancelled {
            do {
                try await Task.sleep(nanoseconds: intervalNanoseconds)
            } catch {
                return
            }

            await refreshSelectedMachineStatus()
        }
    }

    private func updateStatus(for machines: [PodmanMachine]) {
        guard !machines.isEmpty else {
            requireMachineSelection(from: machines)
            return
        }

        if machines.count == 1, let machine = machines.first, machine.isDefault {
            if machine.isRunning {
                markMachineReady(machine)
            } else {
                selectedMachine = machine
                status = .stopped(machine)
            }
            return
        }

        if let runningDefault = machines.first(where: { $0.isDefault && $0.isRunning }) {
            markMachineReady(runningDefault)
            return
        }

        requireMachineSelection(from: machines)
    }

    private func requireMachineSelection(from machines: [PodmanMachine]) {
        selectedMachine = nil
        status = machines.isEmpty ? .noMachinesFound : .selectionRequired(machines)
    }

    private func markMachineReady(_ machine: PodmanMachine) {
        selectedMachine = machine
        status = .selected(machine)
        OracleDebugLogger.shared.log("Podman machine marked ready", metadata: [
            "generation": String(configurationGeneration),
            "machine": machine.name,
            "connectionName": machine.connectionName
        ])
        machineReadyHandler?(machine)
    }

    private func isCurrentGeneration(_ generation: Int) -> Bool {
        generation == configurationGeneration
    }

    private func recordCommandFailureIfNeeded(_ error: Error) {
        guard let commandFailure = error as? ContainerRuntimeCommandFailure else {
            return
        }

        commandFailureAlert = RuntimeCommandFailureAlert(failure: commandFailure)
    }
}
