import Foundation
import Observation

@MainActor
@Observable
public final class OracleInstanceViewModel {
    public private(set) var status: OracleInstanceStatus = .missing
    public private(set) var containerLogs: String?
    public private(set) var commandFailureAlert: RuntimeCommandFailureAlert?
    public private(set) var isLoading = true
    public private(set) var isCreating = false
    public private(set) var isMutating = false
    public private(set) var readinessExpired = false
    public private(set) var operationWarning: String?
    public private(set) var legacyAdoptionCandidate: OracleLegacyAdoptionCandidate?
    public var containerSettings: OracleContainerSettings

    private let service: any OracleInstanceServicing
    private let maximumReadinessChecks: Int
    private let readinessCheckDelay: @MainActor @Sendable () async -> Void
    private var activeConfiguration: OracleContainerConfiguration
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var isInvalidated = false
    @ObservationIgnored private var inspectionTask: Task<Void, Never>?
    @ObservationIgnored private var readinessTask: Task<Void, Never>?
    @ObservationIgnored private var mutationTask: Task<Void, Never>?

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
        self.maximumReadinessChecks = max(1, maximumReadinessChecks)
        self.readinessCheckDelay = readinessCheckDelay
        self.activeConfiguration = containerSettings.containerConfiguration()
    }

    public func clearCommandFailureAlert() {
        commandFailureAlert = nil
    }

    public func loadStatus() async {
        guard !isInvalidated, !isMutating, !Task.isCancelled else { return }
        let generation = supersedeReadWork()
        if status.details == nil {
            activeConfiguration = containerSettings.containerConfiguration()
        }
        let configuration = activeConfiguration
        let task = Task {
            await refreshStatus(configuration: configuration, generation: generation)
            guard isCurrent(generation) else { return }
            inspectionTask = nil
            beginReadinessPolling(configuration: configuration, generation: generation)
        }
        inspectionTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    public func invalidate() {
        isInvalidated = true
        _ = supersedeReadWork()
        legacyAdoptionCandidate = nil
    }

    public func waitForMutation() async {
        await mutationTask?.value
    }

    public func createInstance() async {
        guard case .missing = status else { return }
        let configuration = containerSettings.containerConfiguration()
        await mutate("create", configuration: configuration, isCreating: true) {
            try await self.service.createInstance(configuration: configuration)
        }
    }

    public func adoptLegacyInstance(_ candidate: OracleLegacyAdoptionCandidate) async {
        guard legacyAdoptionCandidate?.identity == candidate.identity else { return }
        let configuration = containerSettings.containerConfiguration()
        await mutate("adopt", configuration: configuration) {
            try await self.service.adoptLegacyInstance(configuration: configuration, candidate: candidate)
        }
    }

    public func startInstance() async {
        guard case let .stopped(details) = status else { return }
        let configuration = activeConfiguration
        await mutate("start", configuration: configuration) {
            try await self.service.startInstance(configuration: configuration, target: details.target)
        }
    }

    public func stopInstance() async {
        let details: OracleContainerDetails
        switch status {
        case let .running(current), let .ready(current): details = current
        case .missing, .creating, .stopped, .failed: return
        }
        let configuration = activeConfiguration
        await mutate("stop", configuration: configuration) {
            try await self.service.stopInstance(configuration: configuration, target: details.target)
        }
    }

    public func stopInstanceBeforeTermination() async {
        await waitForMutation()
        await stopInstance()
    }

    public func deleteInstance(preservesVolume: Bool) async {
        let details: OracleContainerDetails
        switch status {
        case let .stopped(current), let .ready(current): details = current
        case .missing, .creating, .running, .failed: return
        }
        let configuration = activeConfiguration
        await mutate("delete", configuration: configuration) {
            try await self.service.deleteInstance(
                configuration: configuration,
                target: details.target,
                preservesVolume: preservesVolume
            )
        }
    }

    private func mutate(
        _ operation: String,
        configuration: OracleContainerConfiguration,
        isCreating: Bool = false,
        action: @escaping @MainActor () async throws -> Void
    ) async {
        guard !isInvalidated, !isMutating, !Task.isCancelled else { return }
        let generation = supersedeReadWork()
        activeConfiguration = configuration
        isMutating = true
        self.isCreating = isCreating
        operationWarning = nil
        commandFailureAlert = nil
        OracleDebugLogger.shared.log("Oracle instance mutation started", metadata: [
            "operation": operation,
            "generation": String(generation)
        ])

        // This task owns the mutation even if the initiating view or runtime session goes away.
        let task = Task {
            defer {
                self.isCreating = false
                isMutating = false
                mutationTask = nil
                beginReadinessPolling(configuration: configuration, generation: generation)
            }
            guard isCurrent(generation) else { return }
            do {
                try await action()
            } catch {
                guard isCurrent(generation) else { return }
                operationWarning = Self.userMessage(for: error)
                recordCommandFailure(error)
                OracleDebugLogger.shared.log("Oracle instance mutation did not complete successfully", metadata: [
                    "operation": operation,
                    "generation": String(generation)
                ])
            }

            // A failed or timed-out command can still have changed the backend. Do not
            // allow another mutation until we have reconciled or made the state unavailable.
            guard isCurrent(generation) else { return }
            await refreshStatus(configuration: configuration, generation: generation)
        }
        mutationTask = task
        await task.value
    }

    private func refreshStatus(configuration: OracleContainerConfiguration, generation: Int) async {
        do {
            let observed = try await service.inspectInstance(configuration: configuration)
            guard isCurrent(generation) else { return }
            legacyAdoptionCandidate = nil
            status = observed
            isLoading = false
            if case .running = observed {} else { readinessExpired = false }
        } catch {
            guard isCurrent(generation) else { return }
            legacyAdoptionCandidate = (error as? OracleLegacyAdoptionRequired)?.candidate
            if commandFailureAlert == nil { recordCommandFailure(error) }
            status = .failed(message: Self.userMessage(for: error))
            isLoading = false
            readinessExpired = false
            containerLogs = nil
            OracleDebugLogger.shared.log("Oracle instance inspection failed", metadata: ["generation": String(generation)])
        }
    }

    private func beginReadinessPolling(configuration: OracleContainerConfiguration, generation: Int) {
        guard isCurrent(generation), case .running = status else { return }
        readinessTask = Task {
            defer {
                if isCurrent(generation) { readinessTask = nil }
            }
            for _ in 1..<maximumReadinessChecks {
                await readinessCheckDelay()
                guard isCurrent(generation) else { return }
                await refreshStatus(configuration: configuration, generation: generation)
                guard isCurrent(generation), case .running = status else { return }
            }

            guard isCurrent(generation), case let .running(details) = status else { return }
            readinessExpired = true
            OracleDebugLogger.shared.log("Oracle instance readiness check expired", metadata: ["generation": String(generation)])
            let logs = try? await service.containerLogs(configuration: configuration, target: details.target)
            guard isCurrent(generation), status.details?.target == details.target else { return }
            containerLogs = logs
        }
    }

    private func supersedeReadWork() -> Int {
        generation += 1
        inspectionTask?.cancel()
        inspectionTask = nil
        readinessTask?.cancel()
        readinessTask = nil
        containerLogs = nil
        readinessExpired = false
        return generation
    }

    private func isCurrent(_ generation: Int) -> Bool {
        !isInvalidated && generation == self.generation && !Task.isCancelled
    }

    private func recordCommandFailure(_ error: any Error) {
        let failure = (error as? ContainerRuntimeCommandFailure)
            ?? (error as? OracleVolumeRemovalFailure)?.commandFailure
        if let failure { commandFailureAlert = RuntimeCommandFailureAlert(failure: failure) }
    }

    private static func userMessage(for error: any Error) -> String {
        (error as? any LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
