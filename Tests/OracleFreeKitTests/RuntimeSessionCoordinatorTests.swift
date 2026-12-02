import Testing
@testable import OracleFreeKit

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct RuntimeSessionCoordinatorTests {
    @Test func clearingSelectionDiscardsPendingActivation() async {
        let backend = SessionTestBackend(suspendAvailability: true)
        let session = RuntimeSessionCoordinator(factory: SessionTestFactory(backend), settings: .default)
        let work = session.selectRuntime(.docker, executablePaths: .empty)
        await backend.waitForAvailabilityProbe()

        session.selectRuntime(nil, executablePaths: .empty)
        #expect(session.instance == nil)
        await backend.finishAvailabilityProbe()
        await work?.value
        #expect(session.instance == nil)
        #expect(await backend.inspectionCount == 0)
    }

    @Test func clearingSelectionCancelsInitialContainerInspection() async {
        let backend = SessionTestBackend(suspendInspection: true)
        let session = RuntimeSessionCoordinator(factory: SessionTestFactory(backend), settings: .default)
        let work = session.selectRuntime(.docker, executablePaths: .empty)
        await backend.waitForInspection()

        session.selectRuntime(nil, executablePaths: .empty)
        await backend.finishInspection()
        await work?.value

        #expect(await backend.inspectionWasCancelled)
        #expect(session.instance == nil)
    }

    @Test func podmanUsesChosenMachineBackendAndHidesActionsWhenItStops() async {
        let machine = PodmanMachine(
            id: "other", name: "other", isRunning: true, isDefault: false, connectionName: "other-root"
        )
        let scopedBackend = SessionTestBackend()
        let podman = SessionTestPodman(machine: machine, scopedBackend: scopedBackend)
        let session = RuntimeSessionCoordinator(factory: SessionTestFactory(podman), settings: .default)
        await session.selectRuntime(.podman, executablePaths: .empty)?.value
        #expect(session.instance == nil)

        session.machineSelection.select(machine)
        await session.updateMachineSession()?.value
        #expect(await podman.scopedMachines == [machine])
        #expect(await scopedBackend.inspectionCount == 1)
        #expect(session.instance?.status == .missing)

        await podman.stopReportingMachine()
        await session.machineSelection.refreshSelectedMachineStatus()
        #expect(session.instance == nil)
    }
}

private struct SessionTestFactory: ContainerRuntimeFactory {
    let backend: any ContainerRuntime

    init(_ backend: any ContainerRuntime) {
        self.backend = backend
    }

    func makeRuntime(for kind: ContainerRuntimeKind, executablePaths: ContainerRuntimeExecutablePaths) -> any ContainerRuntime {
        backend
    }
}

private actor SessionTestBackend: ContainerRuntime {
    let suspendAvailability: Bool
    let suspendInspection: Bool
    private(set) var inspectionCount = 0
    private(set) var inspectionWasCancelled = false
    private var probe: CheckedContinuation<Void, Never>?
    private var waiter: CheckedContinuation<Void, Never>?
    private var inspection: CheckedContinuation<Void, Never>?
    private var inspectionWaiter: CheckedContinuation<Void, Never>?

    init(suspendAvailability: Bool = false, suspendInspection: Bool = false) {
        self.suspendAvailability = suspendAvailability
        self.suspendInspection = suspendInspection
    }

    func validateAvailability() async throws {
        guard suspendAvailability else { return }
        await withCheckedContinuation { continuation in
            probe = continuation
            waiter?.resume()
            waiter = nil
        }
    }

    func waitForAvailabilityProbe() async {
        guard probe == nil else { return }
        await withCheckedContinuation { waiter = $0 }
    }

    func finishAvailabilityProbe() {
        probe?.resume()
        probe = nil
    }

    func inspectContainer(named name: String) async throws -> ContainerInspection? {
        inspectionCount += 1
        if suspendInspection {
            await withCheckedContinuation { continuation in
                inspection = continuation
                inspectionWaiter?.resume()
                inspectionWaiter = nil
            }
            inspectionWasCancelled = Task.isCancelled
        }
        return nil
    }

    func waitForInspection() async {
        guard inspection == nil else { return }
        await withCheckedContinuation { inspectionWaiter = $0 }
    }

    func finishInspection() {
        inspection?.resume()
        inspection = nil
    }

    func listContainers() async throws -> [ContainerSummary] { [] }
    func createContainer(configuration: OracleContainerConfiguration) async throws {}
    func startContainer(named name: String) async throws {}
    func stopContainer(named name: String) async throws {}
    func deleteContainer(named name: String) async throws {}
    func deleteVolume(named name: String) async throws {}
    func containerLogs(named name: String) async throws -> String { "" }
}

private actor SessionTestPodman: PodmanRuntime {
    private var machine: PodmanMachine?
    private let scopedBackend: SessionTestBackend
    private(set) var scopedMachines: [PodmanMachine] = []

    init(machine: PodmanMachine, scopedBackend: SessionTestBackend) {
        self.machine = machine
        self.scopedBackend = scopedBackend
    }

    func stopReportingMachine() { machine = nil }
    func discoverMachines() async throws -> [PodmanMachine] { machine.map { [$0] } ?? [] }
    func startMachine(named name: String) async throws {}

    func containerRuntime(for machine: PodmanMachine) async throws -> any ContainerRuntime {
        scopedMachines.append(machine)
        return scopedBackend
    }

    func listContainers() async throws -> [ContainerSummary] { [] }
    func createContainer(configuration: OracleContainerConfiguration) async throws {}
    func startContainer(named name: String) async throws {}
    func stopContainer(named name: String) async throws {}
    func deleteContainer(named name: String) async throws {}
    func deleteVolume(named name: String) async throws {}
    func containerLogs(named name: String) async throws -> String { "" }
}
