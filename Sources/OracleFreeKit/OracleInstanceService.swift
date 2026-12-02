import Foundation

public protocol OracleInstanceServicing: Sendable {
    func inspectInstance(configuration: OracleContainerConfiguration) async throws -> OracleInstanceStatus
    func adoptLegacyInstance(
        configuration: OracleContainerConfiguration,
        candidate: OracleLegacyAdoptionCandidate
    ) async throws
    func createInstance(configuration: OracleContainerConfiguration) async throws
    func startInstance(configuration: OracleContainerConfiguration, target: OracleInstanceTarget) async throws
    func stopInstance(configuration: OracleContainerConfiguration, target: OracleInstanceTarget) async throws
    func deleteInstance(
        configuration: OracleContainerConfiguration,
        target: OracleInstanceTarget,
        preservesVolume: Bool
    ) async throws
    func containerLogs(configuration: OracleContainerConfiguration, target: OracleInstanceTarget) async throws -> String
}

public extension OracleInstanceServicing {
    func adoptLegacyInstance(
        configuration: OracleContainerConfiguration,
        candidate: OracleLegacyAdoptionCandidate
    ) async throws {
        throw OracleInstanceIdentityError.adoptionUnavailable
    }
}

public actor OracleInstanceService: OracleInstanceServicing {
    private let runtime: any ContainerRuntime
    private let sessionID = UUID()
    private var approvedLegacyIdentity: OracleLegacyAdoptionCandidate.Identity?

    public init(runtime: any ContainerRuntime) {
        self.runtime = runtime
    }

    public func inspectInstance(configuration: OracleContainerConfiguration) async throws -> OracleInstanceStatus {
        guard let inspection = try await findInstance(configuration: configuration) else {
            OracleDebugLogger.shared.log("Oracle container absent", metadata: ["containerName": configuration.containerName])
            return .missing
        }

        try requireManagementApproval(for: inspection)
        let container = inspection.summary
        let details = OracleContainerDetails(
            containerID: container.id,
            containerName: container.name,
            image: container.image,
            hostPort: inspection.hostPort,
            databasePort: OracleContainerConfiguration.default.databasePort,
            volumeName: inspection.volumeName,
            state: container.state,
            status: container.status,
            connectionInfo: inspection.hostPort.map {
                OracleConnectionInfo(
                    host: "localhost", port: $0, serviceName: "FREEPDB1", username: "system",
                    password: inspection.isAppManaged ? inspection.configuredPassword : nil
                )
            }
        )
        let isRunning = container.state.lowercased() == "running"
        let isReady = isRunning && (inspection.health.map { $0.lowercased() == "healthy" }
            ?? Self.isReadyStatus(container.status))
        OracleDebugLogger.shared.log("Oracle container inspected", metadata: [
            "containerID": container.id,
            "containerName": container.name,
            "instanceState": isReady ? "ready" : (isRunning ? "running" : "stopped")
        ])

        guard isRunning else { return .stopped(details) }
        return isReady ? .ready(details) : .running(details)
    }

    public func adoptLegacyInstance(
        configuration: OracleContainerConfiguration,
        candidate: OracleLegacyAdoptionCandidate
    ) async throws {
        guard candidate.identity.sessionID == sessionID,
              candidate.target.name == configuration.containerName,
              let inspection = try await findInstance(configuration: configuration),
              !inspection.isAppManaged,
              legacyCandidate(for: inspection).identity == candidate.identity else {
            throw OracleInstanceIdentityError.targetChanged(candidate.target.name)
        }
        try Task.checkCancellation()
        approvedLegacyIdentity = candidate.identity
    }

    public func createInstance(configuration: OracleContainerConfiguration) async throws {
        if let existing = try await findInstance(configuration: configuration) {
            try requireManagementApproval(for: existing)
            throw OracleInstanceIdentityError.managedInstanceExists(existing.summary.name)
        }
        try await runtime.createContainer(configuration: configuration)
    }

    public func startInstance(configuration: OracleContainerConfiguration, target: OracleInstanceTarget) async throws {
        let inspection = try await verifyTarget(target, configuration: configuration)
        try await runtime.startContainer(named: inspection.summary.id)
    }

    public func stopInstance(configuration: OracleContainerConfiguration, target: OracleInstanceTarget) async throws {
        let inspection = try await verifyTarget(target, configuration: configuration)
        try await runtime.stopContainer(named: inspection.summary.id)
    }

    public func deleteInstance(
        configuration: OracleContainerConfiguration,
        target: OracleInstanceTarget,
        preservesVolume: Bool
    ) async throws {
        let inspection = try await verifyTarget(target, configuration: configuration)
        try await runtime.deleteContainer(named: inspection.summary.id)
        if approvedLegacyIdentity?.target == target { approvedLegacyIdentity = nil }
        guard !preservesVolume, let volumeName = inspection.volumeName, !volumeName.isEmpty else { return }

        do {
            // A replacement may have appeared while removal was in flight. The runtime also
            // refuses to remove a volume still in use by any container; never force removal.
            guard try await runtime.inspectContainer(named: target.id) == nil,
                  try await runtime.inspectContainer(named: target.name) == nil else {
                throw OracleInstanceIdentityError.targetChanged(target.name)
            }
            try await runtime.deleteVolume(named: volumeName)
        } catch {
            throw OracleVolumeRemovalFailure(volumeName: volumeName, commandFailure: error as? ContainerRuntimeCommandFailure)
        }
    }

    public func containerLogs(configuration: OracleContainerConfiguration, target: OracleInstanceTarget) async throws -> String {
        let inspection = try await verifyTarget(target, configuration: configuration)
        try Task.checkCancellation()
        return try await runtime.containerLogs(named: inspection.summary.id)
    }

    private func findInstance(configuration: OracleContainerConfiguration) async throws -> ContainerInspection? {
        let name = configuration.containerName
        let named = try await runtime.inspectContainer(named: name)
        if let named, named.isAppManaged {
            try Self.verifyIdentity(named, named: name)
            return named
        }

        let managed = try await runtime.findManagedContainers().filter(\.isAppManaged)
        if managed.count > 1 {
            throw OracleInstanceIdentityError.multipleManagedInstances
        }
        if let existing = managed.first {
            try Self.verifyIdentity(existing, named: existing.summary.name)
            return existing
        }

        if let named {
            try Self.verifyIdentity(named, named: name)
            guard Self.isRecognizedOracleImage(named.summary.image) else {
                throw OracleInstanceIdentityError.nameInUse(name)
            }
        }
        return named
    }

    private func verifyTarget(
        _ target: OracleInstanceTarget,
        configuration: OracleContainerConfiguration
    ) async throws -> ContainerInspection {
        guard !target.id.isEmpty,
              let inspection = try await runtime.inspectContainer(named: target.name),
              inspection.summary.id == target.id,
              inspection.volumeName == target.volumeName else {
            throw OracleInstanceIdentityError.targetChanged(target.name)
        }
        try Self.verifyIdentity(inspection, named: target.name)
        if !inspection.isAppManaged {
            guard target.name == configuration.containerName, Self.isRecognizedOracleImage(inspection.summary.image) else {
                throw OracleInstanceIdentityError.nameInUse(target.name)
            }
        }
        try requireManagementApproval(for: inspection)
        return inspection
    }

    private func requireManagementApproval(for inspection: ContainerInspection) throws {
        guard !inspection.isAppManaged else { return }
        let candidate = legacyCandidate(for: inspection)
        guard candidate.identity == approvedLegacyIdentity else {
            throw OracleLegacyAdoptionRequired(candidate: candidate)
        }
    }

    private func legacyCandidate(for inspection: ContainerInspection) -> OracleLegacyAdoptionCandidate {
        let container = inspection.summary
        return OracleLegacyAdoptionCandidate(
            identity: .init(
                sessionID: sessionID,
                target: .init(id: container.id, name: container.name, volumeName: inspection.volumeName),
                image: container.image
            ),
            hostPort: inspection.hostPort
        )
    }

    private static func verifyIdentity(_ inspection: ContainerInspection, named name: String) throws {
        let id = inspection.summary.id
        guard !name.isEmpty, inspection.summary.name == name,
              id.wholeMatch(of: /[A-Za-z0-9_][A-Za-z0-9_-]*/) != nil else {
            throw OracleInstanceIdentityError.targetChanged(name)
        }
    }

    private static func isRecognizedOracleImage(_ image: String) -> Bool {
        let repository = image.prefix { $0 != ":" && $0 != "@" }
        return ["ghcr.io/gvenzl/oracle-free", "gvenzl/oracle-free",
                "docker.io/gvenzl/oracle-free", "index.docker.io/gvenzl/oracle-free"].contains {
            repository == $0[...]
        }
    }

    private static func isReadyStatus(_ status: String) -> Bool {
        let normalizedStatus = status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalizedStatus == "healthy"
            || normalizedStatus.contains("(healthy)")
            || normalizedStatus.contains("health: healthy")
    }
}

public struct OracleLegacyAdoptionRequired: LocalizedError, Sendable {
    public let candidate: OracleLegacyAdoptionCandidate

    public var errorDescription: String? {
        "Confirm in the main window before managing the existing Oracle Database Free container."
    }
}

enum OracleInstanceIdentityError: LocalizedError {
    case nameInUse(String)
    case targetChanged(String)
    case managedInstanceExists(String)
    case multipleManagedInstances
    case adoptionUnavailable

    var errorDescription: String? {
        switch self {
        case let .nameInUse(name):
            return "A container named \(name) already exists and could not be verified as this app's Oracle Database Free instance. No changes were made."
        case let .targetChanged(name):
            return "The container named \(name) is missing or no longer matches the inspected instance. No changes were made."
        case let .managedInstanceExists(name):
            return "Oracle Free App already manages the container named \(name)."
        case .multipleManagedInstances:
            return "More than one container on this runtime was created by Oracle Free App. Set the container name in Configuration to the instance you want to manage."
        case .adoptionUnavailable:
            return "This runtime session cannot adopt an existing container."
        }
    }
}

struct OracleVolumeRemovalFailure: LocalizedError {
    let volumeName: String
    let commandFailure: ContainerRuntimeCommandFailure?

    var errorDescription: String? {
        "The container delete command finished, but removal of volume \(volumeName) could not be confirmed. The volume may still exist or be in use by another container."
    }
}
