import Foundation
import Observation

@MainActor
@Observable
public final class OracleInstanceViewModel {
    public private(set) var status: OracleInstanceStatus
    public private(set) var containerLogs: String?
    public private(set) var commandFailureAlert: RuntimeCommandFailureAlert?
    public var containerSettings: OracleContainerSettings

    private let service: any OracleInstanceServicing
    private let maximumReadinessChecks: Int
    private let readinessCheckDelay: @MainActor @Sendable () async -> Void
    private var activeConfiguration: OracleContainerConfiguration
    private var operationGeneration = 0

    public init(
        service: any OracleInstanceServicing,
        containerSettings: OracleContainerSettings = .default,
        maximumReadinessChecks: Int = 60,
        readinessCheckDelay: @escaping @MainActor @Sendable () async -> Void = {
            try? await Task.sleep(for: .seconds(2))
        }
    ) {
        self.service = service
        self.containerSettings = containerSettings
        self.maximumReadinessChecks = maximumReadinessChecks
        self.readinessCheckDelay = readinessCheckDelay
        self.activeConfiguration = containerSettings.containerConfiguration()
        self.status = .missing
        self.commandFailureAlert = nil
    }

    public func clearCommandFailureAlert() {
        commandFailureAlert = nil
    }

    public func loadStatus() async {
        let generation = beginOperation("loadStatus", configuration: activeConfiguration)
        await refreshStatus(after: nil, configuration: activeConfiguration, generation: generation)
    }

    public func createInstance() async {
        let configuration = containerSettings.containerConfiguration()
        let generation = beginOperation("createInstance", configuration: configuration)
        activeConfiguration = configuration
        status = .creating
        await refreshStatus(
            after: {
                try await self.service.createInstance(configuration: configuration)
            },
            configuration: configuration,
            generation: generation,
            waitsForReadiness: true
        )
    }

    public func startInstance() async {
        let configuration = activeConfiguration
        let generation = beginOperation("startInstance", configuration: configuration)
        if case let .stopped(details) = status {
            status = .running(Self.startingDetails(from: details))
        }
        await refreshStatus(
            after: {
                try await self.service.startInstance(configuration: configuration)
            },
            configuration: configuration,
            generation: generation,
            waitsForReadiness: true
        )
    }

    public func stopInstance() async {
        let configuration = activeConfiguration
        let generation = beginOperation("stopInstance", configuration: configuration)
        await refreshStatus(
            after: {
                try await self.service.stopInstance(configuration: configuration)
            },
            configuration: configuration,
            generation: generation
        )
    }

    public func stopInstanceBeforeTermination() async {
        switch status {
        case .creating, .running, .ready:
            do {
                try await service.stopInstance(configuration: activeConfiguration)
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                recordCommandFailureIfNeeded(error)
                status = .failed(message: message)
            }
        case .missing, .stopped, .failed:
            return
        }
    }

    public func deleteInstance() async {
        await deleteInstance(preservesVolume: false)
    }

    public func deleteInstance(preservesVolume: Bool) async {
        let configuration = activeConfiguration
        let generation = beginOperation("deleteInstance", configuration: configuration)
        await refreshStatus(
            after: {
                try await self.service.deleteInstance(
                    configuration: configuration,
                    preservesVolume: preservesVolume
                )
            },
            configuration: configuration,
            generation: generation
        )

        if case .missing = status {
            activeConfiguration = containerSettings.containerConfiguration()
        }
    }

    private func refreshStatus(
        after action: (() async throws -> Void)?,
        configuration: OracleContainerConfiguration,
        generation: Int,
        waitsForReadiness: Bool = false
    ) async {
        do {
            if let action {
                try await action()
            }
            guard isCurrentOperation(generation) else {
                logStaleOperation("action completed", generation: generation)
                return
            }
            let inspectedStatus = try await service.inspectInstance(configuration: configuration)
            guard isCurrentOperation(generation) else {
                logStaleOperation("inspect completed", generation: generation)
                return
            }
            if waitsForReadiness {
                guard let readinessStatus = try await waitForReadiness(
                    startingWith: inspectedStatus,
                    configuration: configuration,
                    generation: generation
                ) else {
                    return
                }
                status = readinessStatus
            } else {
                status = inspectedStatus
            }
            OracleDebugLogger.shared.log("Oracle instance status refreshed", metadata: [
                "generation": String(generation),
                "status": String(describing: status),
                "containerName": configuration.containerName
            ])
            await updateContainerLogs(for: status, configuration: configuration)
        } catch {
            guard isCurrentOperation(generation) else {
                logStaleOperation("failure completed", generation: generation)
                return
            }
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            recordCommandFailureIfNeeded(error)
            status = .failed(message: message)
            containerLogs = try? await service.containerLogs(configuration: configuration)
            OracleDebugLogger.shared.log("Oracle instance operation failed", metadata: [
                "generation": String(generation),
                "containerName": configuration.containerName,
                "message": message
            ])
        }
    }

    private func waitForReadiness(
        startingWith initialStatus: OracleInstanceStatus,
        configuration: OracleContainerConfiguration,
        generation: Int
    ) async throws -> OracleInstanceStatus? {
        var currentStatus = initialStatus

        for checkIndex in 0..<maximumReadinessChecks {
            guard isCurrentOperation(generation) else {
                logStaleOperation("readiness check", generation: generation)
                return nil
            }

            switch currentStatus {
            case let .running(details):
                status = .running(details)
                OracleDebugLogger.shared.log("Oracle instance readiness pending", metadata: [
                    "generation": String(generation),
                    "checkIndex": String(checkIndex),
                    "maximumChecks": String(maximumReadinessChecks),
                    "containerStatus": details.status
                ])
                guard checkIndex < maximumReadinessChecks - 1 else {
                    return currentStatus
                }
                await readinessCheckDelay()
                guard isCurrentOperation(generation) else {
                    logStaleOperation("readiness delay", generation: generation)
                    return nil
                }
                currentStatus = try await service.inspectInstance(configuration: configuration)
            case .missing, .creating, .stopped, .ready, .failed:
                return currentStatus
            }
        }

        return currentStatus
    }

    private func updateContainerLogs(
        for status: OracleInstanceStatus,
        configuration: OracleContainerConfiguration
    ) async {
        switch status {
        case .running, .failed:
            containerLogs = try? await service.containerLogs(configuration: configuration)
            OracleDebugLogger.shared.log("Oracle container logs refreshed", metadata: [
                "containerName": configuration.containerName,
                "hasLogs": String(containerLogs?.isEmpty == false)
            ])
        case .missing, .creating, .stopped, .ready:
            containerLogs = nil
        }
    }

    private static func startingDetails(from details: OracleContainerDetails) -> OracleContainerDetails {
        OracleContainerDetails(
            containerName: details.containerName,
            image: details.image,
            hostPort: details.hostPort,
            databasePort: details.databasePort,
            volumeName: details.volumeName,
            state: "running",
            status: "starting",
            connectionInfo: details.connectionInfo
        )
    }

    private func recordCommandFailureIfNeeded(_ error: Error) {
        guard let commandFailure = error as? ContainerRuntimeCommandFailure else {
            return
        }

        commandFailureAlert = RuntimeCommandFailureAlert(failure: commandFailure)
    }

    private func beginOperation(_ name: String, configuration: OracleContainerConfiguration) -> Int {
        operationGeneration += 1
        OracleDebugLogger.shared.log("Oracle instance operation started", metadata: [
            "operation": name,
            "generation": String(operationGeneration),
            "containerName": configuration.containerName,
            "image": configuration.image,
            "hostPort": String(configuration.hostPort),
            "databasePort": String(configuration.databasePort),
            "volumeName": configuration.volumeName.isEmpty ? "<empty>" : configuration.volumeName
        ])
        return operationGeneration
    }

    private func isCurrentOperation(_ generation: Int) -> Bool {
        generation == operationGeneration
    }

    private func logStaleOperation(_ phase: String, generation: Int) {
        OracleDebugLogger.shared.log("Ignoring stale Oracle instance operation result", metadata: [
            "phase": phase,
            "generation": String(generation),
            "currentGeneration": String(operationGeneration)
        ])
    }
}
