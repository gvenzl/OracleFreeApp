import Foundation

public struct OracleContainerDetails: Equatable, Sendable {
    public let containerID: String
    public let containerName: String
    public let image: String
    public let hostPort: Int?
    public let databasePort: Int
    public let volumeName: String?
    public let state: String
    public let status: String
    public let connectionInfo: OracleConnectionInfo?

    public var target: OracleInstanceTarget {
        OracleInstanceTarget(id: containerID, name: containerName, volumeName: volumeName)
    }

    public init(
        containerID: String = "",
        containerName: String,
        image: String,
        hostPort: Int?,
        databasePort: Int,
        volumeName: String?,
        state: String,
        status: String,
        connectionInfo: OracleConnectionInfo?
    ) {
        self.containerID = containerID
        self.containerName = containerName
        self.image = image
        self.hostPort = hostPort
        self.databasePort = databasePort
        self.volumeName = volumeName
        self.state = state
        self.status = status
        self.connectionInfo = connectionInfo
    }

    public static let `default` = OracleContainerDetails(
        containerID: "preview-oracle-free",
        containerName: OracleContainerConfiguration.default.containerName,
        image: OracleContainerConfiguration.default.image,
        hostPort: OracleContainerConfiguration.default.hostPort,
        databasePort: OracleContainerConfiguration.default.databasePort,
        volumeName: OracleContainerConfiguration.default.volumeName,
        state: "running",
        status: "healthy",
        connectionInfo: .default
    )
}

public struct OracleInstanceTarget: Equatable, Sendable {
    public let id: String
    public let name: String
    public let volumeName: String?

    public init(id: String, name: String, volumeName: String?) {
        self.id = id
        self.name = name
        self.volumeName = volumeName
    }
}

public struct OracleLegacyAdoptionCandidate: Equatable, Identifiable, Sendable {
    // Port and health reporting can change as the same container starts.
    struct Identity: Equatable, Sendable {
        let sessionID: UUID
        let target: OracleInstanceTarget
        let image: String
    }

    let identity: Identity
    public let hostPort: Int?

    public var id: String { target.id }
    public var target: OracleInstanceTarget { identity.target }
    public var image: String { identity.image }
}
