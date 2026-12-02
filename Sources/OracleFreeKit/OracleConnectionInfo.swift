public struct OracleConnectionInfo: Equatable, Sendable {
    public let host: String
    public let port: Int
    public let serviceName: String
    public let username: String
    public let password: String?

    /// The value used to initialize the container, not a verified live database credential.
    public var configuredInitialPassword: String? { password }

    public init(host: String, port: Int, serviceName: String, username: String, password: String? = nil) {
        self.host = host
        self.port = port
        self.serviceName = serviceName
        self.username = username
        self.password = password
    }

    public var connectionString: String {
        let credentials = password.map { "\(username)/\($0)" } ?? username
        return "\(credentials)@\(host):\(port)/\(serviceName)"
    }

    public static let `default` = OracleConnectionInfo(
        host: "localhost",
        port: 1521,
        serviceName: "FREEPDB1",
        username: "system",
        password: "OracleFree123"
    )
}
