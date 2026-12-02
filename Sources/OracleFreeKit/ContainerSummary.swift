public struct ContainerSummary: Equatable, Sendable {
    public let id: String
    public let name: String
    public let image: String
    public let state: String
    public let status: String

    public init(id: String, name: String, image: String, state: String, status: String) {
        self.id = id
        self.name = name
        self.image = image
        self.state = state
        self.status = status
    }
}

public struct ContainerInspection: Equatable, Sendable {
    public let summary: ContainerSummary
    public let hostPort: Int?
    public let volumeName: String?
    public let health: String?
    public let isAppManaged: Bool
    public let configuredPassword: String?

    public init(
        summary: ContainerSummary, hostPort: Int?, volumeName: String?, health: String?,
        isAppManaged: Bool, configuredPassword: String? = nil
    ) {
        self.summary = summary
        self.hostPort = hostPort
        self.volumeName = volumeName
        self.health = health
        self.isAppManaged = isAppManaged
        self.configuredPassword = configuredPassword
    }
}
