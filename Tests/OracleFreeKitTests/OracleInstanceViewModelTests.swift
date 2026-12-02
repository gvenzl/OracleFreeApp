import Foundation
import Observation
import Testing
@testable import OracleFreeKit

@MainActor
struct OracleInstanceViewModelTests {
    @Test(.timeLimit(.minutes(1))) func initialAttachReturnsWhileReadinessPollingContinues() async {
        let delay = InstanceTestGate()
        let service = InstanceServiceFake(statuses: [.running(.default), .ready(.default)])
        let viewModel = makeViewModel(service, delay: { await delay.pause() })

        await viewModel.loadStatus()
        #expect(viewModel.status == .running(.default))
        #expect(!viewModel.isLoading)
        #expect(!viewModel.isMutating)

        await delay.waitForEntry()
        await delay.release()
        await waitForChange { viewModel.status == .ready(.default) }
        #expect(await service.inspectionCount == 2)
    }

    @Test(.timeLimit(.minutes(1))) func canStopAnInstanceWhileReadinessIsPending() async {
        let delay = InstanceTestGate()
        let service = InstanceServiceFake(statuses: [.running(.default), .stopped(.default)])
        let viewModel = makeViewModel(service, delay: { await delay.pause() })
        await viewModel.loadStatus()
        await delay.waitForEntry()

        await viewModel.stopInstance()
        await delay.release()

        #expect(viewModel.status == .stopped(.default))
        #expect(await service.actions == [.stop(OracleContainerDetails.default.target)])
    }

    @Test(.timeLimit(.minutes(1))) func conflictingMutationAndRefreshAreIgnoredWhileCreateIsInFlight() async {
        let command = InstanceTestGate()
        let service = InstanceServiceFake(statuses: [.ready(.default)], actionGate: command)
        let viewModel = makeViewModel(service)
        let create = Task { await viewModel.createInstance() }
        await command.waitForEntry()

        #expect(viewModel.isMutating)
        #expect(viewModel.isCreating)
        #expect(viewModel.status == .missing)
        await viewModel.createInstance()
        await viewModel.stopInstance()
        await viewModel.loadStatus()
        #expect(await service.inspectionCount == 0)
        #expect(await service.actions == [.create(.default)])

        await command.release()
        await viewModel.waitForMutation()
        await create.value
        #expect(!viewModel.isMutating)
        #expect(!viewModel.isCreating)
        #expect(viewModel.status == .ready(.default))
    }

    @Test(.timeLimit(.minutes(1))) func invalidationSuppressesOldInspectionEvenIfItReturnsAfterCancellation() async {
        let inspect = InstanceTestGate()
        let service = InstanceServiceFake(statuses: [.ready(.default)], firstInspectionGate: inspect)
        let viewModel = makeViewModel(service)
        let read = Task { await viewModel.loadStatus() }
        await inspect.waitForEntry()

        viewModel.invalidate()
        await inspect.release()
        await read.value
        await viewModel.createInstance()

        #expect(viewModel.status == .missing)
        #expect(await service.firstInspectionWasCancelled)
        #expect(await service.actions.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func invalidationLetsAnIssuedMutationSettleWithoutPublishingToTheOldSession() async {
        let command = InstanceTestGate()
        let service = InstanceServiceFake(statuses: [.ready(.default)], actionGate: command)
        let viewModel = makeViewModel(service)
        let create = Task { await viewModel.createInstance() }
        await command.waitForEntry()

        viewModel.invalidate()
        #expect(viewModel.isMutating)
        await command.release()
        await viewModel.waitForMutation()
        await create.value

        #expect(!viewModel.isMutating)
        #expect(viewModel.status == .missing)
        #expect(await service.inspectionCount == 0)
        #expect(await service.actions == [.create(.default)])
    }

    @Test(.timeLimit(.minutes(1))) func oldLogsAreCancelledWhenAStopReplacesTheReadinessTask() async {
        let logs = InstanceTestGate()
        let service = InstanceServiceFake(statuses: [.running(.default), .stopped(.default)], logGate: logs)
        let viewModel = makeViewModel(service, checks: 1)
        await viewModel.loadStatus()
        await logs.waitForEntry()
        #expect(viewModel.readinessExpired)

        await viewModel.stopInstance()
        await logs.release()
        await logs.waitForExit()

        #expect(viewModel.status == .stopped(.default))
        #expect(viewModel.containerLogs == nil)
        #expect(!viewModel.readinessExpired)
        #expect(await service.logReadWasCancelled)
    }

    @Test(.timeLimit(.minutes(1))) func readinessExpiryShowsLogsAndCheckingAgainCanRecover() async {
        let service = InstanceServiceFake(statuses: [.running(.default), .ready(.default)])
        let viewModel = makeViewModel(service, checks: 1)

        await viewModel.loadStatus()
        await waitForChange { viewModel.containerLogs != nil }
        #expect(viewModel.readinessExpired)
        #expect(viewModel.containerLogs == "startup logs")

        await viewModel.loadStatus()
        #expect(viewModel.status == .ready(.default))
        #expect(!viewModel.readinessExpired)
        #expect(viewModel.containerLogs == nil)
    }

    @Test func reconcilesPartialDeletionAndReportsTheLeftoverVolume() async {
        let failure = ContainerRuntimeCommandFailure(
            runtimeName: "Docker", operation: .deleteVolume, message: "volume is in use", output: "volume is in use"
        )
        let service = InstanceServiceFake(
            statuses: [.ready(.default), .missing],
            actionError: OracleVolumeRemovalFailure(volumeName: "oracle-free-data", commandFailure: failure)
        )
        let viewModel = makeViewModel(service)

        await viewModel.loadStatus()
        await viewModel.deleteInstance(preservesVolume: false)

        #expect(viewModel.status == .missing)
        #expect(viewModel.operationWarning?.contains("oracle-free-data") == true)
        #expect(viewModel.commandFailureAlert == RuntimeCommandFailureAlert(failure: failure))
        #expect(await service.actions == [.delete(.default, OracleContainerDetails.default.target, preservesVolume: false)])
    }

    @Test(.timeLimit(.minutes(1))) func timedOutMutationIsReconciledBeforeTheNextAction() async {
        let timeout = ContainerRuntimeCommandFailure(
            runtimeName: "Docker", operation: .createContainer, message: "timed out",
            output: "create output", termination: .timedOut(60_000_000_000)
        )
        let reconciliation = InstanceTestGate()
        let service = InstanceServiceFake(
            statuses: [.ready(.default)], firstInspectionGate: reconciliation, actionError: timeout
        )
        let viewModel = makeViewModel(service)

        let create = Task { await viewModel.createInstance() }
        await reconciliation.waitForEntry()
        #expect(viewModel.isMutating)
        #expect(viewModel.status == .missing)
        await viewModel.createInstance()
        await reconciliation.release()
        await create.value

        #expect(viewModel.status == .ready(.default))
        #expect(!viewModel.isMutating)
        #expect(viewModel.operationWarning?.contains("Timed out") == true)
        #expect(viewModel.commandFailureAlert == RuntimeCommandFailureAlert(failure: timeout))
        #expect(await service.actions == [.create(.default)])
    }

    @Test func failedReconciliationDisablesMutationsUntilStatusIsKnown() async {
        let unavailable = ContainerRuntimeCommandFailure(
            runtimeName: "Docker", operation: .listContainers, message: "cannot connect"
        )
        let service = InstanceServiceFake(statuses: [.missing], firstInspectionError: unavailable)
        let viewModel = makeViewModel(service)

        await viewModel.createInstance()
        await viewModel.createInstance()
        #expect(await service.actions == [.create(.default)])
        guard case .failed = viewModel.status else {
            Issue.record("Unknown backend state must not look missing")
            return
        }
        await viewModel.loadStatus()
        #expect(viewModel.status == .missing)
    }

    @Test func settingChangesDoNotRetargetAnAttachedInstance() async {
        let service = InstanceServiceFake(statuses: [.stopped(.default), .ready(.default), .missing])
        let viewModel = makeViewModel(service)
        await viewModel.loadStatus()
        viewModel.containerSettings.containerName = "new-oracle"
        viewModel.containerSettings.volumeName = "new-data"

        await viewModel.startInstance()
        await viewModel.deleteInstance(preservesVolume: true)

        #expect(await service.actions == [
            .start(OracleContainerDetails.default.target),
            .delete(.default, OracleContainerDetails.default.target, preservesVolume: true)
        ])
    }

    @Test(.timeLimit(.minutes(1))) func adoptionStaysNonActionableUntilConfirmationFinishes() async {
        let candidate = OracleLegacyAdoptionCandidate(
            identity: .init(
                sessionID: UUID(), target: OracleContainerDetails.default.target, image: OracleContainerDetails.default.image
            ),
            hostPort: nil
        )
        let gate = InstanceTestGate()
        let service = InstanceServiceFake(
            statuses: [.ready(.default)],
            actionGate: gate,
            firstInspectionError: OracleLegacyAdoptionRequired(candidate: candidate)
        )
        let viewModel = makeViewModel(service)
        await viewModel.loadStatus()
        #expect(viewModel.legacyAdoptionCandidate == candidate)
        #expect(viewModel.status.details == nil)
        let pendingContent = String(describing: OracleInstanceView(viewModel: viewModel).body)
        #expect(pendingContent.contains("Review Adoption"))
        #expect(!pendingContent.contains("Delete Oracle Database Free"))
        await viewModel.createInstance()
        await viewModel.startInstance()
        await viewModel.stopInstanceBeforeTermination()
        await viewModel.deleteInstance(preservesVolume: false)
        #expect(await service.actions.isEmpty)

        let staleCandidate = OracleLegacyAdoptionCandidate(
            identity: .init(sessionID: UUID(), target: candidate.target, image: candidate.image),
            hostPort: nil
        )
        await viewModel.adoptLegacyInstance(staleCandidate)
        #expect(await service.actions.isEmpty)

        let confirm = Task { await viewModel.adoptLegacyInstance(candidate) }
        await gate.waitForEntry()
        #expect(viewModel.isMutating)
        #expect(viewModel.status.details == nil)
        await viewModel.adoptLegacyInstance(candidate)
        await gate.release()
        await confirm.value

        #expect(!viewModel.isMutating)
        #expect(viewModel.legacyAdoptionCandidate == nil)
        #expect(viewModel.status == .ready(.default))
        #expect(await service.actions == [.adopt(candidate)])
    }

    private func makeViewModel(
        _ service: InstanceServiceFake,
        checks: Int = 3,
        delay: @escaping @MainActor @Sendable () async -> Void = {}
    ) -> OracleInstanceViewModel {
        OracleInstanceViewModel(service: service, maximumReadinessChecks: checks, readinessCheckDelay: delay)
    }

    private func waitForChange(until predicate: @MainActor () -> Bool) async {
        while !predicate() {
            await withCheckedContinuation { continuation in
                withObservationTracking {
                    _ = predicate()
                } onChange: {
                    continuation.resume()
                }
            }
        }
    }
}

private actor InstanceServiceFake: OracleInstanceServicing {
    enum Action: Equatable {
        case create(OracleContainerConfiguration)
        case adopt(OracleLegacyAdoptionCandidate)
        case start(OracleInstanceTarget)
        case stop(OracleInstanceTarget)
        case delete(OracleContainerConfiguration, OracleInstanceTarget, preservesVolume: Bool)
    }

    private var statuses: [OracleInstanceStatus]
    private let actionGate: InstanceTestGate?
    private let firstInspectionGate: InstanceTestGate?
    private let logGate: InstanceTestGate?
    private let actionError: (any Error)?
    private let firstInspectionError: (any Error)?
    private(set) var inspectionCount = 0
    private(set) var actions: [Action] = []
    private(set) var firstInspectionWasCancelled = false
    private(set) var logReadWasCancelled = false

    init(
        statuses: [OracleInstanceStatus],
        actionGate: InstanceTestGate? = nil,
        firstInspectionGate: InstanceTestGate? = nil,
        logGate: InstanceTestGate? = nil,
        actionError: (any Error)? = nil,
        firstInspectionError: (any Error)? = nil
    ) {
        self.statuses = statuses
        self.actionGate = actionGate
        self.firstInspectionGate = firstInspectionGate
        self.logGate = logGate
        self.actionError = actionError
        self.firstInspectionError = firstInspectionError
    }

    func inspectInstance(configuration: OracleContainerConfiguration) async throws -> OracleInstanceStatus {
        inspectionCount += 1
        let isFirst = inspectionCount == 1
        if isFirst, let firstInspectionError { throw firstInspectionError }
        let status = statuses.count > 1 ? statuses.removeFirst() : statuses[0]
        if isFirst, let firstInspectionGate {
            await firstInspectionGate.pause()
            firstInspectionWasCancelled = Task.isCancelled
        }
        return status
    }

    func createInstance(configuration: OracleContainerConfiguration) async throws {
        try await perform(.create(configuration))
    }

    func adoptLegacyInstance(configuration: OracleContainerConfiguration, candidate: OracleLegacyAdoptionCandidate) async throws {
        try await perform(.adopt(candidate))
    }

    func startInstance(configuration: OracleContainerConfiguration, target: OracleInstanceTarget) async throws {
        try await perform(.start(target))
    }

    func stopInstance(configuration: OracleContainerConfiguration, target: OracleInstanceTarget) async throws {
        try await perform(.stop(target))
    }

    func deleteInstance(configuration: OracleContainerConfiguration, target: OracleInstanceTarget, preservesVolume: Bool) async throws {
        try await perform(.delete(configuration, target, preservesVolume: preservesVolume))
    }

    func containerLogs(configuration: OracleContainerConfiguration, target: OracleInstanceTarget) async throws -> String {
        if let logGate {
            await logGate.pause()
            logReadWasCancelled = Task.isCancelled
            await logGate.markExited()
        }
        return "startup logs"
    }

    private func perform(_ action: Action) async throws {
        actions.append(action)
        if let actionGate { await actionGate.pause() }
        if let actionError { throw actionError }
    }
}

private actor InstanceTestGate {
    private var blocked: CheckedContinuation<Void, Never>?
    private var entryWaiter: CheckedContinuation<Void, Never>?
    private var hasExited = false
    private var exitWaiter: CheckedContinuation<Void, Never>?

    func pause() async {
        await withCheckedContinuation {
            blocked = $0
            entryWaiter?.resume()
            entryWaiter = nil
        }
    }

    func waitForEntry() async {
        guard blocked == nil else { return }
        await withCheckedContinuation { entryWaiter = $0 }
    }

    func release() {
        blocked?.resume()
        blocked = nil
    }

    func markExited() {
        hasExited = true
        exitWaiter?.resume()
        exitWaiter = nil
    }

    func waitForExit() async {
        guard !hasExited else { return }
        await withCheckedContinuation { exitWaiter = $0 }
    }
}
