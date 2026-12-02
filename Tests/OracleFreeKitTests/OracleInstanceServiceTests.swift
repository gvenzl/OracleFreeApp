import Testing
@testable import OracleFreeKit

struct OracleInstanceServiceTests {
    @Test func reportsMissingContainer() async throws {
        let service = OracleInstanceService(runtime: InstanceRuntimeFake())
        #expect(try await service.inspectInstance(configuration: .default) == .missing)
    }

    @Test func attachesUsingActualPortAndVolumeAfterSettingsChange() async throws {
        let runtime = InstanceRuntimeFake(container: inspection(hostPort: 31521, volumeName: "existing-data"))
        let service = OracleInstanceService(runtime: runtime)

        guard case let .ready(details) = try await service.inspectInstance(configuration: .default) else {
            Issue.record("Expected a ready instance")
            return
        }
        #expect(details.containerID == "container-1")
        #expect(details.hostPort == 31521)
        #expect(details.volumeName == "existing-data")
        #expect(details.connectionInfo?.password == nil)
        #expect(details.connectionInfo?.connectionString == "system@localhost:31521/FREEPDB1")

        try await service.deleteInstance(configuration: .default, target: details.target, preservesVolume: false)
        #expect(await runtime.commands == [.delete("container-1"), .deleteVolume("existing-data")])
    }

    @Test func reattachesToLabeledInstanceAfterChangingTheConfiguredName() async throws {
        let existing = inspection(hostPort: 31521, volumeName: "existing-data")
        let unrelated = inspection(id: "unrelated", name: "future-name", image: "busybox", isAppManaged: false)
        let runtime = InstanceRuntimeFake(container: existing, otherContainers: [unrelated])
        let service = OracleInstanceService(runtime: runtime)
        var settings = OracleContainerSettings.default
        settings.containerName = "future-name"
        let configuration = settings.containerConfiguration()

        let status = try await service.inspectInstance(configuration: configuration)
        let details = try #require(status.details)
        #expect(details.containerID == "container-1")
        #expect(details.containerName == "oracle-free")
        #expect(details.hostPort == 31521)
        #expect(details.volumeName == "existing-data")
        try await service.stopInstance(configuration: configuration, target: details.target)
        #expect(await runtime.commands == [.stop("container-1")])
    }

    @Test func refusesToGuessBetweenLabeledContainersWhenNeitherHasTheConfiguredName() async {
        let runtime = InstanceRuntimeFake(otherContainers: [
            inspection(id: "first", name: "first"), inspection(id: "second", name: "second")
        ])
        let service = OracleInstanceService(runtime: runtime)

        await #expect(throws: OracleInstanceIdentityError.self) {
            try await service.inspectInstance(configuration: .default)
        }
        await #expect(throws: OracleInstanceIdentityError.self) {
            try await service.createInstance(configuration: .default)
        }
        #expect(await runtime.commands.isEmpty)
    }

    @Test func doesNotGuessMissingBindingsOrUseUnstructuredHealthOverStructuredHealth() async throws {
        let runtime = InstanceRuntimeFake(container: inspection(hostPort: nil, volumeName: nil, health: "unhealthy"))
        let service = OracleInstanceService(runtime: runtime)

        guard case let .running(details) = try await service.inspectInstance(configuration: .default) else {
            Issue.record("Expected structured health to take precedence")
            return
        }
        #expect(details.hostPort == nil)
        #expect(details.volumeName == nil)
        #expect(details.connectionInfo == nil)
        try await service.deleteInstance(configuration: .default, target: details.target, preservesVolume: false)
        #expect(await runtime.commands == [.delete("container-1")])
    }

    @Test func connectionUsesReportedPasswordInsteadOfCurrentDefault() async throws {
        let runtime = InstanceRuntimeFake(container: inspection(configuredPassword: "existing password"))
        let service = OracleInstanceService(runtime: runtime)
        let status = try await service.inspectInstance(configuration: .default)
        #expect(status.details?.connectionInfo?.configuredInitialPassword == "existing password")
    }

    @Test(arguments: ["busybox", "docker.io/ghcr.io/gvenzl/oracle-free", "ghcr.io/gvenzl/oracle-free-copy:latest"])
    func serviceDoesNotDeleteAnUnrelatedContainerWithTheSameName(_ image: String) async {
        let runtime = InstanceRuntimeFake(container: inspection(image: image, isAppManaged: false))
        let service = OracleInstanceService(runtime: runtime)

        await #expect(throws: OracleInstanceIdentityError.self) {
            try await service.inspectInstance(configuration: .default)
        }
        await #expect(throws: OracleInstanceIdentityError.self) {
            try await service.deleteInstance(configuration: .default, target: target(), preservesVolume: false)
        }
        await #expect(throws: OracleInstanceIdentityError.self) {
            try await service.createInstance(configuration: .default)
        }
        #expect(await runtime.commands.isEmpty)
    }

    @Test func legacyContainerCanBeAdoptedWithoutAPublishedPortOrMatchingDefaults() async throws {
        let image = "docker.io/gvenzl/oracle-free:23-slim"
        let runtime = InstanceRuntimeFake(container: inspection(
            image: image, hostPort: nil, volumeName: "old-data", state: "exited", isAppManaged: false
        ))
        let service = OracleInstanceService(runtime: runtime)
        let candidate = try await adoptionCandidate(from: service)
        #expect(candidate.target == .init(id: "container-1", name: "oracle-free", volumeName: "old-data"))
        #expect(candidate.image == image)
        #expect(candidate.hostPort == nil)

        try await service.adoptLegacyInstance(configuration: .default, candidate: candidate)
        #expect(await runtime.commands.isEmpty)
        let status = try await service.inspectInstance(configuration: .default)
        let details = try #require(status.details)
        #expect(status == .stopped(details))
        #expect(details.connectionInfo == nil)
        try await service.startInstance(configuration: .default, target: details.target)

        await runtime.setContainer(inspection(
            image: image, hostPort: 31521, volumeName: "old-data", isAppManaged: false, configuredPassword: "not verified"
        ))
        let afterStart = try await service.inspectInstance(configuration: .default)
        #expect(afterStart.details?.connectionInfo?.connectionString == "system@localhost:31521/FREEPDB1")
        try await service.stopInstance(configuration: .default, target: details.target)
        #expect(await runtime.commands == [.start("container-1"), .stop("container-1")])
    }

    @Test func exactDefaultLegacyMatchCannotBeOperatedWithoutConsent() async {
        let runtime = InstanceRuntimeFake(container: inspection(isAppManaged: false))
        let service = OracleInstanceService(runtime: runtime)

        await #expect(throws: OracleLegacyAdoptionRequired.self) {
            try await service.inspectInstance(configuration: .default)
        }
        await #expect(throws: OracleLegacyAdoptionRequired.self) {
            try await service.createInstance(configuration: .default)
        }
        await #expect(throws: OracleLegacyAdoptionRequired.self) {
            try await service.startInstance(configuration: .default, target: target())
        }
        await #expect(throws: OracleLegacyAdoptionRequired.self) {
            try await service.stopInstance(configuration: .default, target: target())
        }
        await #expect(throws: OracleLegacyAdoptionRequired.self) {
            try await service.containerLogs(configuration: .default, target: target())
        }
        await #expect(throws: OracleLegacyAdoptionRequired.self) {
            try await service.deleteInstance(configuration: .default, target: target(), preservesVolume: false)
        }
        #expect(await runtime.commands.isEmpty)
    }

    @Test func approvalRechecksStableMetadataAndCannotTransferToAnotherSession() async throws {
        let runtime = InstanceRuntimeFake(container: inspection(isAppManaged: false))
        let service = OracleInstanceService(runtime: runtime)
        let candidate = try await adoptionCandidate(from: service)

        await runtime.setContainer(inspection(volumeName: "replacement-volume", isAppManaged: false))
        await #expect(throws: OracleInstanceIdentityError.self) {
            try await service.adoptLegacyInstance(configuration: .default, candidate: candidate)
        }
        await runtime.setContainer(inspection(image: "ghcr.io/gvenzl/oracle-free:other", isAppManaged: false))
        await #expect(throws: OracleInstanceIdentityError.self) {
            try await service.adoptLegacyInstance(configuration: .default, candidate: candidate)
        }
        await runtime.setContainer(inspection(id: "replacement", isAppManaged: false))
        await #expect(throws: OracleInstanceIdentityError.self) {
            try await service.adoptLegacyInstance(configuration: .default, candidate: candidate)
        }

        let replacement = try await adoptionCandidate(from: service)
        try await service.adoptLegacyInstance(configuration: .default, candidate: replacement)
        let otherSession = OracleInstanceService(runtime: runtime)
        await #expect(throws: OracleInstanceIdentityError.self) {
            try await otherSession.adoptLegacyInstance(configuration: .default, candidate: replacement)
        }
        await #expect(throws: OracleLegacyAdoptionRequired.self) {
            try await otherSession.stopInstance(configuration: .default, target: replacement.target)
        }
        await runtime.setContainer(inspection(id: "replacement", volumeName: nil, isAppManaged: false))
        await #expect(throws: OracleInstanceIdentityError.self) {
            try await service.deleteInstance(configuration: .default, target: replacement.target, preservesVolume: false)
        }
        let changedMount = try await adoptionCandidate(from: service)
        #expect(changedMount.target.volumeName == nil)
        #expect(await runtime.commands.isEmpty)
    }

    @Test(arguments: ["", "-fake", "with spaces", "some/path"])
    func anUnusableContainerIDIsNeverOfferedForAdoption(_ id: String) async {
        let runtime = InstanceRuntimeFake(container: inspection(id: id, isAppManaged: false))
        let service = OracleInstanceService(runtime: runtime)
        await #expect(throws: OracleInstanceIdentityError.self) {
            try await service.inspectInstance(configuration: .default)
        }
        #expect(await runtime.commands.isEmpty)
    }

    @Test func containerFoundByIDRatherThanExactNameIsNotAnAdoptionCandidate() async {
        let runtime = InstanceRuntimeFake(container: inspection(id: "oracle-free", name: "different", isAppManaged: false))
        let service = OracleInstanceService(runtime: runtime)
        await #expect(throws: OracleInstanceIdentityError.self) {
            try await service.inspectInstance(configuration: .default)
        }
    }

    @Test func rejectsReplacedContainerAndChangedMountBeforeMutation() async throws {
        let runtime = InstanceRuntimeFake(container: inspection(id: "replacement"))
        let service = OracleInstanceService(runtime: runtime)

        await #expect(throws: OracleInstanceIdentityError.self) {
            try await service.startInstance(configuration: .default, target: target())
        }
        await #expect(throws: OracleInstanceIdentityError.self) {
            try await service.stopInstance(configuration: .default, target: target())
        }
        await #expect(throws: OracleInstanceIdentityError.self) {
            try await service.containerLogs(configuration: .default, target: target())
        }
        await runtime.setContainer(inspection(volumeName: "replacement-volume"))
        await #expect(throws: OracleInstanceIdentityError.self) {
            try await service.startInstance(configuration: .default, target: target())
        }
        await #expect(throws: OracleInstanceIdentityError.self) {
            try await service.stopInstance(configuration: .default, target: target())
        }
        await #expect(throws: OracleInstanceIdentityError.self) {
            try await service.deleteInstance(configuration: .default, target: target(), preservesVolume: false)
        }
        #expect(await runtime.commands.isEmpty)
    }

    @Test func usesVerifiedIDForStartStopLogsAndPreservingDelete() async throws {
        let runtime = InstanceRuntimeFake(container: inspection())
        let service = OracleInstanceService(runtime: runtime)

        try await service.startInstance(configuration: .default, target: target())
        try await service.stopInstance(configuration: .default, target: target())
        #expect(try await service.containerLogs(configuration: .default, target: target()) == "startup logs")
        try await service.deleteInstance(configuration: .default, target: target(), preservesVolume: true)

        #expect(await runtime.commands == [.start("container-1"), .stop("container-1"), .logs("container-1"), .delete("container-1")])
    }

    @Test func reportsSharedVolumeSeparatelyAfterRemovingContainer() async throws {
        let runtime = InstanceRuntimeFake(container: inspection(), sharedVolume: true)
        let service = OracleInstanceService(runtime: runtime)

        await #expect(throws: OracleVolumeRemovalFailure.self) {
            try await service.deleteInstance(configuration: .default, target: target(), preservesVolume: false)
        }
        #expect(await runtime.commands == [.delete("container-1"), .deleteVolume("oracle-free-data")])
        #expect(try await service.inspectInstance(configuration: .default) == .missing)
    }

    @Test(arguments: [true, false])
    func leavesVolumeAloneWhenContainerIDOrNameStillExistsAfterDeletion(sameID: Bool) async throws {
        let remaining = sameID ? inspection(name: "renamed") : inspection(id: "replacement")
        let runtime = InstanceRuntimeFake(container: inspection(), containerAfterDelete: remaining)
        let service = OracleInstanceService(runtime: runtime)
        await #expect(throws: OracleVolumeRemovalFailure.self) {
            try await service.deleteInstance(configuration: .default, target: target(), preservesVolume: false)
        }
        #expect(await runtime.commands == [.delete("container-1")])
    }

    @Test func createsWithDesiredConfigurationWhenNameIsFree() async throws {
        let runtime = InstanceRuntimeFake()
        let service = OracleInstanceService(runtime: runtime)
        try await service.createInstance(configuration: .default)
        #expect(await runtime.commands == [.create(.default)])
    }

    private func target() -> OracleInstanceTarget {
        OracleInstanceTarget(id: "container-1", name: "oracle-free", volumeName: "oracle-free-data")
    }

    private func adoptionCandidate(from service: OracleInstanceService) async throws -> OracleLegacyAdoptionCandidate {
        do {
            _ = try await service.inspectInstance(configuration: .default)
        } catch let required as OracleLegacyAdoptionRequired {
            return required.candidate
        }
        throw OracleInstanceIdentityError.adoptionUnavailable
    }

    private func inspection(
        id: String = "container-1",
        name: String = "oracle-free",
        image: String = "ghcr.io/gvenzl/oracle-free",
        hostPort: Int? = 1521,
        volumeName: String? = "oracle-free-data",
        health: String? = "healthy",
        state: String = "running",
        isAppManaged: Bool = true,
        configuredPassword: String? = nil
    ) -> ContainerInspection {
        ContainerInspection(
            summary: ContainerSummary(id: id, name: name, image: image, state: state, status: "Up (healthy)"),
            hostPort: hostPort,
            volumeName: volumeName,
            health: health,
            isAppManaged: isAppManaged,
            configuredPassword: configuredPassword
        )
    }
}

private actor InstanceRuntimeFake: ContainerRuntime {
    enum Command: Equatable {
        case create(OracleContainerConfiguration)
        case start(String)
        case stop(String)
        case delete(String)
        case deleteVolume(String)
        case logs(String)
    }

    private(set) var commands: [Command] = []
    private var container: ContainerInspection?
    private let otherContainers: [ContainerInspection]
    private let sharedVolume: Bool
    private let containerAfterDelete: ContainerInspection?

    init(
        container: ContainerInspection? = nil, otherContainers: [ContainerInspection] = [],
        sharedVolume: Bool = false, containerAfterDelete: ContainerInspection? = nil
    ) {
        self.container = container
        self.otherContainers = otherContainers
        self.sharedVolume = sharedVolume
        self.containerAfterDelete = containerAfterDelete
    }

    func setContainer(_ container: ContainerInspection?) {
        self.container = container
    }

    func listContainers() async throws -> [ContainerSummary] { container.map { [$0.summary] } ?? [] }
    func inspectContainer(named name: String) async throws -> ContainerInspection? {
        ((container.map { [$0] } ?? []) + otherContainers).first {
            $0.summary.name == name || $0.summary.id == name
        }
    }

    func findManagedContainers() async throws -> [ContainerInspection] {
        ((container.map { [$0] } ?? []) + otherContainers).filter(\.isAppManaged)
    }
    func createContainer(configuration: OracleContainerConfiguration) async throws { commands.append(.create(configuration)) }
    func startContainer(named name: String) async throws { commands.append(.start(name)) }
    func stopContainer(named name: String) async throws { commands.append(.stop(name)) }
    func deleteContainer(named name: String) async throws {
        commands.append(.delete(name))
        container = containerAfterDelete
    }

    func deleteVolume(named name: String) async throws {
        commands.append(.deleteVolume(name))
        if sharedVolume {
            throw ContainerRuntimeCommandFailure(runtimeName: "Docker", operation: .deleteVolume, message: "volume is in use")
        }
    }

    func containerLogs(named name: String) async throws -> String {
        commands.append(.logs(name))
        return "startup logs"
    }
}
