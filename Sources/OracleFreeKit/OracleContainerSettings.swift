import Foundation

public struct OracleContainerSettings: Codable, Equatable, Sendable {
    public var image: String
    public var containerName: String
    public var hostPort: Int
    public var volumeName: String
    public var password: String
    public var debugLoggingEnabled: Bool
    private var normalizedExtraEnvironmentVariables: [ContainerEnvironmentVariable]
    public var extraEnvironmentVariables: [ContainerEnvironmentVariable] {
        get {
            normalizedExtraEnvironmentVariables
        }
        set {
            normalizedExtraEnvironmentVariables = Self.normalizedExtraEnvironmentVariables(newValue)
        }
    }

    public init(
        image: String,
        containerName: String,
        hostPort: Int,
        volumeName: String,
        password: String,
        extraEnvironmentVariables: [ContainerEnvironmentVariable],
        debugLoggingEnabled: Bool = false
    ) {
        self.image = image
        self.containerName = containerName
        self.hostPort = hostPort
        self.volumeName = volumeName
        self.password = password
        self.debugLoggingEnabled = debugLoggingEnabled
        self.normalizedExtraEnvironmentVariables = Self.normalizedExtraEnvironmentVariables(extraEnvironmentVariables)
    }

    enum CodingKeys: String, CodingKey {
        case image
        case containerName
        case hostPort
        case volumeName
        case password
        case debugLoggingEnabled
        case extraEnvironmentVariables
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            image: try container.decode(String.self, forKey: .image),
            containerName: try container.decode(String.self, forKey: .containerName),
            hostPort: try container.decode(Int.self, forKey: .hostPort),
            volumeName: try container.decode(String.self, forKey: .volumeName),
            password: try container.decode(String.self, forKey: .password),
            extraEnvironmentVariables: try container.decode(
                [ContainerEnvironmentVariable].self,
                forKey: .extraEnvironmentVariables
            ),
            debugLoggingEnabled: try container.decodeIfPresent(Bool.self, forKey: .debugLoggingEnabled) ?? false
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(image, forKey: .image)
        try container.encode(containerName, forKey: .containerName)
        try container.encode(hostPort, forKey: .hostPort)
        try container.encode(volumeName, forKey: .volumeName)
        try container.encode(password, forKey: .password)
        try container.encode(debugLoggingEnabled, forKey: .debugLoggingEnabled)
        try container.encode(extraEnvironmentVariables, forKey: .extraEnvironmentVariables)
    }

    public static let `default` = OracleContainerSettings(
        image: "ghcr.io/gvenzl/oracle-free",
        containerName: "oracle-free",
        hostPort: 1521,
        volumeName: "oracle-free-data",
        password: "OracleFree123",
        extraEnvironmentVariables: [],
        debugLoggingEnabled: false
    )

    public func containerConfiguration() -> OracleContainerConfiguration {
        OracleContainerConfiguration(
            containerName: containerName,
            image: image,
            databasePort: 1521,
            hostPort: hostPort,
            volumeName: volumeName,
            healthCheck: ContainerHealthCheckConfiguration(
                command: "healthcheck.sh",
                interval: "10s",
                timeout: "5s",
                retries: 10
            ),
            environmentVariables: environmentVariables
        )
    }

    private var environmentVariables: [ContainerEnvironmentVariable] {
        [
            ContainerEnvironmentVariable(name: "ORACLE_PASSWORD", value: password)
        ] + extraEnvironmentVariables.compactMap { variable in
            let name = Self.normalizedEnvironmentVariableName(variable.name)
            guard !name.isEmpty, !Self.isReservedPasswordEnvironmentVariableName(name) else {
                return nil
            }

            return ContainerEnvironmentVariable(
                name: name,
                value: variable.value.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
    }

    private static func normalizedExtraEnvironmentVariables(
        _ variables: [ContainerEnvironmentVariable]
    ) -> [ContainerEnvironmentVariable] {
        variables.map { variable in
            ContainerEnvironmentVariable(
                name: normalizedEnvironmentVariableName(variable.name),
                value: variable.value
            )
        }
    }

    fileprivate static func normalizedEnvironmentVariableName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    fileprivate static func isReservedPasswordEnvironmentVariableName(_ name: String) -> Bool {
        name == "ORACLE_PASSWORD" || name == "ORACLE_PWD"
    }
}

struct OracleContainerSettingsDraft {
    struct EnvironmentRow: Identifiable {
        let id = UUID()
        private var uppercaseName: String
        var value: String

        var name: String {
            get { uppercaseName }
            set { uppercaseName = newValue.uppercased() }
        }

        init(name: String, value: String) {
            self.uppercaseName = name.uppercased()
            self.value = value
        }
    }

    enum ValidationError: LocalizedError, Equatable {
        case missingImage
        case missingContainerName
        case invalidHostPort
        case invalidEnvironmentKey(row: Int)
        case reservedEnvironmentKey(row: Int)
        case duplicateEnvironmentKey(row: Int)

        var errorDescription: String? {
            switch self {
            case .missingImage:
                "Enter a container image."
            case .missingContainerName:
                "Enter a container name."
            case .invalidHostPort:
                "Enter a host port from 1 to 65535."
            case let .invalidEnvironmentKey(row):
                "Enter a valid environment key in row \(row). Start with a letter or underscore, and use only letters, digits, and underscores."
            case let .reservedEnvironmentKey(row):
                "The key in row \(row) is reserved. Set the database password in the Password field."
            case let .duplicateEnvironmentKey(row):
                "The environment key in row \(row) is already used."
            }
        }
    }

    var image: String
    var containerName: String
    var hostPort: String
    var volumeName: String
    var password: String
    var environmentRows: [EnvironmentRow]

    init(settings: OracleContainerSettings) {
        image = settings.image
        containerName = settings.containerName
        hostPort = String(settings.hostPort)
        volumeName = settings.volumeName
        password = settings.password
        environmentRows = settings.extraEnvironmentVariables.map { EnvironmentRow(name: $0.name, value: $0.value) }
    }

    func validatedSettings(debugLoggingEnabled: Bool) throws(ValidationError) -> OracleContainerSettings {
        let image = image.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !image.isEmpty else { throw .missingImage }
        let containerName = containerName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !containerName.isEmpty else { throw .missingContainerName }
        guard
            hostPort.utf8.allSatisfy({ (48...57).contains($0) }),
            let port = Int(hostPort),
            (1...65_535).contains(port)
        else { throw .invalidHostPort }

        var keys = Set<String>()
        var variables: [ContainerEnvironmentVariable] = []
        for (index, row) in environmentRows.enumerated() {
            let number = index + 1
            let name = OracleContainerSettings.normalizedEnvironmentVariableName(row.name)
            if name.isEmpty, row.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                continue
            }
            guard name.range(of: #"^[A-Z_][A-Z0-9_]*$"#, options: .regularExpression) != nil else {
                throw .invalidEnvironmentKey(row: number)
            }
            guard !OracleContainerSettings.isReservedPasswordEnvironmentVariableName(name) else {
                throw .reservedEnvironmentKey(row: number)
            }
            guard keys.insert(name).inserted else {
                throw .duplicateEnvironmentKey(row: number)
            }
            variables.append(ContainerEnvironmentVariable(name: name, value: row.value))
        }

        return OracleContainerSettings(
            image: image,
            containerName: containerName,
            hostPort: port,
            volumeName: volumeName.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password,
            extraEnvironmentVariables: variables,
            debugLoggingEnabled: debugLoggingEnabled
        )
    }
}
