import Foundation

struct ContainerRuntimeCLI: Sendable {
    typealias Runner = @Sendable (ContainerRuntimeOperation, [String]) async throws -> ContainerRuntimeCommandResult

    let runtimeName: String
    let run: Runner

    init(commandPath: String, runtimeName: String) {
        self.runtimeName = runtimeName
        run = { operation, arguments in
            try await ContainerRuntimeProcessRunner.runCommand(
                commandPath: commandPath, runtimeName: runtimeName, operation: operation, arguments: arguments
            )
        }
    }

    init(runtimeName: String, runner: @escaping Runner) {
        self.runtimeName = runtimeName
        run = runner
    }

    init(runtimeName: String, runner: @escaping @Sendable ([String]) async throws -> Data) {
        self.init(runtimeName: runtimeName) { _, arguments in
            let stdout = try await runner(arguments)
            return .init(stdout: stdout, stderr: Data(), termination: .exited(0))
        }
    }

    func prefixing(_ prefix: [String]) -> Self {
        Self(runtimeName: runtimeName) { operation, arguments in
            try await run(operation, prefix + arguments)
        }
    }

    func output(_ operation: ContainerRuntimeOperation, _ arguments: [String]) async throws -> Data {
        let result = try await run(operation, arguments)
        guard result.termination == .exited(0) else {
            throw result.failure(runtimeName: runtimeName, operation: operation)
        }
        return result.stdout
    }

    func json<Value: Decodable>(
        _ type: Value.Type,
        _ operation: ContainerRuntimeOperation,
        _ arguments: [String],
        context: String
    ) async throws -> Value {
        let result: ContainerRuntimeCommandResult
        do {
            result = try await run(operation, arguments)
        } catch let failure as ContainerRuntimeCommandFailure
            where operation == .listMachines && failure.operation == .listMachines && failure.isTimeout
        {
            // Older injected runners append the timeout notice to their captured machine-list output.
            let suffix = "\n\(failure.message)"
            let output = failure.output.hasSuffix(suffix) ? String(failure.output.dropLast(suffix.count)) : failure.output
            guard let value = try? JSONDecoder().decode(type, from: Data(output.utf8)) else { throw failure }
            return value
        }

        if result.termination == .exited(0) {
            return try decodeRuntimeJSON(type, from: result.stdout, context: context)
        }
        // Only complete, single JSON discovery documents can prove the intended read finished.
        if case .timedOut = result.termination,
           operation == .listMachines || operation == .listContainers,
           result.stderr.isEmpty,
           let value = try? JSONDecoder().decode(type, from: result.stdout) {
            OracleDebugLogger.shared.log("Recovered complete runtime discovery payload", metadata: [
                "operation": operation.actionDescription, "stdoutBytes": String(result.stdout.count)
            ])
            return value
        }
        throw result.failure(runtimeName: runtimeName, operation: operation)
    }
}

func decodeRuntimeJSON<Value: Decodable>(_ type: Value.Type, from data: Data, context: String) throws -> Value {
    do {
        return try JSONDecoder().decode(type, from: data)
    } catch {
        OracleDebugLogger.shared.log("Invalid runtime JSON", metadata: [
            "context": context, "stdoutBytes": String(data.count)
        ])
        throw ContainerRuntimeDataError.invalidRuntimeJSON(context: context)
    }
}

struct RuntimeContainerCommands: Sendable {
    static let managedLabel = "com.gvenzl.OracleFreeApp.managed"
    static let dataDirectory = "/opt/oracle/oradata"

    let cli: ContainerRuntimeCLI

    func inspect(named name: String) async throws -> ContainerInspection? {
        let records: [ContainerInspectRecord]
        do {
            records = try await cli.json(
                [ContainerInspectRecord].self, .inspectContainer, ["container", "inspect", "--", name],
                context: "\(cli.runtimeName) container inspection"
            )
        } catch let failure as ContainerRuntimeCommandFailure where failure.indicatesMissingContainer(named: name) {
            return nil
        }
        guard records.count <= 1 else {
            throw ContainerRuntimeDataError.invalidRuntimeJSON(context: "\(cli.runtimeName) container inspection")
        }
        guard let record = records.first else { return nil }
        let inspection = record.inspection
        guard !inspection.summary.id.isEmpty, !inspection.summary.name.isEmpty else {
            throw ContainerRuntimeDataError.invalidRuntimeJSON(context: "\(cli.runtimeName) container identity")
        }
        guard inspection.summary.name == name || inspection.summary.id == name else { return nil }
        return inspection
    }

    func findManaged() async throws -> [ContainerInspection] {
        let stdout = try await cli.output(.findManagedContainers, [
            "ps", "--all", "--filter", "label=\(Self.managedLabel)=true", "--quiet", "--no-trunc"
        ])
        let ids = String(decoding: stdout, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        var found: [ContainerInspection] = []
        var seen = Set<String>()
        for id in ids where !id.isEmpty && seen.insert(id).inserted {
            if let record = try await inspect(named: id), record.summary.id == id, record.isAppManaged {
                found.append(record)
            }
        }
        return found
    }

    func create(configuration: OracleContainerConfiguration) async throws {
        var arguments = [
            "run",
            "--detach",
            "--name", configuration.containerName,
            "--publish", "\(configuration.hostPort):\(configuration.databasePort)",
            "--label", "\(Self.managedLabel)=true"
        ]
        let volumeName = configuration.volumeName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !volumeName.isEmpty {
            arguments += ["--volume", "\(volumeName):\(Self.dataDirectory)"]
        }
        arguments += [
            "--health-cmd", configuration.healthCheck.command,
            "--health-interval", configuration.healthCheck.interval,
            "--health-timeout", configuration.healthCheck.timeout,
            "--health-retries", String(configuration.healthCheck.retries)
        ]
        for variable in configuration.environmentVariables {
            arguments += ["-e", variable.assignment]
        }
        arguments.append(configuration.image)
        _ = try await cli.output(.createContainer, arguments)
    }

    func start(named name: String) async throws {
        _ = try await cli.output(.startContainer, ["start", name])
    }

    func stop(named name: String) async throws {
        _ = try await cli.output(.stopContainer, ["stop", name])
    }

    func delete(named name: String) async throws {
        _ = try await cli.output(.deleteContainer, ["rm", "--force", name])
    }

    func deleteVolume(named name: String) async throws {
        _ = try await cli.output(.deleteVolume, ["volume", "rm", "--", name])
    }

    func logs(named name: String) async throws -> String {
        let stdout = try await cli.output(.containerLogs, ["logs", "--tail", "120", name])
        return String(decoding: stdout, as: UTF8.self)
    }
}

private extension ContainerRuntimeCommandFailure {
    func indicatesMissingContainer(named name: String) -> Bool {
        if let termination {
            guard case .exited = termination else { return false }
        } else if isTimeout {
            return false
        }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "Error: no such container \(String(reflecting: name))" { return true }
        let diagnostic = trimmed.lowercased()
        let name = name.lowercased()
        let missing = "no such container: \(name)"
        return diagnostic == missing
            || diagnostic == "error: \(missing)"
            || diagnostic == "error response from daemon: \(missing)"
            || diagnostic == "error: no container with name or id \"\(name)\" found: no such container"
            || diagnostic == "1 errors:\n\(missing)"
            || diagnostic.hasSuffix("msg=\"\(missing)\"")
            || diagnostic.hasSuffix("msg=\"1 errors:\\n\(missing)\"")
    }
}

private struct ContainerInspectRecord: Decodable {
    private struct ConfigurationRecord: Decodable {
        let image: String?
        let labels: [String: String]?
        let environment: [String]?

        enum CodingKeys: String, CodingKey {
            case image = "Image"
            case labels = "Labels"
            case environment = "Env"
        }
    }

    private struct StateRecord: Decodable {
        struct HealthRecord: Decodable {
            let status: String?

            enum CodingKeys: String, CodingKey { case status = "Status" }
        }

        let status: String
        let health: HealthRecord?
        let healthcheck: HealthRecord?

        enum CodingKeys: String, CodingKey {
            case status = "Status"
            case health = "Health"
            case healthcheck = "Healthcheck"
        }
    }

    private struct Mount: Decodable {
        let type: String
        let name: String?
        let destination: String

        enum CodingKeys: String, CodingKey {
            case type = "Type"
            case name = "Name"
            case destination = "Destination"
        }
    }

    private struct PortBinding: Decodable {
        let hostPort: String

        enum CodingKeys: String, CodingKey { case hostPort = "HostPort" }
    }

    private struct Network: Decodable {
        let ports: [String: [PortBinding]?]?

        enum CodingKeys: String, CodingKey { case ports = "Ports" }
    }

    private struct Host: Decodable {
        let portBindings: [String: [PortBinding]?]?

        enum CodingKeys: String, CodingKey { case portBindings = "PortBindings" }
    }

    private let id: String
    private let name: String
    private let image: String?
    private let imageName: String?
    private let config: ConfigurationRecord?
    private let state: StateRecord
    private let mounts: [Mount]?
    private let networkSettings: Network?
    private let hostConfig: Host?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case image = "Image"
        case imageName = "ImageName"
        case config = "Config"
        case state = "State"
        case mounts = "Mounts"
        case networkSettings = "NetworkSettings"
        case hostConfig = "HostConfig"
    }

    var inspection: ContainerInspection {
        let name = name.hasPrefix("/") ? String(name.dropFirst()) : name
        let imageReference = [config?.image, imageName, image].compactMap { $0 }.first { !$0.isEmpty } ?? ""
        let status = state.status.isEmpty ? "unknown" : state.status
        let health = [state.health?.status, state.healthcheck?.status]
            .compactMap { $0?.lowercased() }
            .first { ["healthy", "unhealthy", "starting"].contains($0) }
        let dataMounts = (mounts ?? []).filter { $0.destination == RuntimeContainerCommands.dataDirectory }
        let volume = dataMounts.count == 1 && dataMounts[0].type == "volume" ? dataMounts[0].name : nil
        let managed = config?.labels?[RuntimeContainerCommands.managedLabel] == "true"
        return ContainerInspection(
            summary: .init(id: id, name: name, image: imageReference, state: status, status: health ?? status),
            hostPort: hostPort,
            volumeName: volume.flatMap { $0.isEmpty ? nil : $0 },
            health: health,
            isAppManaged: managed,
            configuredPassword: managed ? configuredPassword : nil
        )
    }

    private var configuredPassword: String? {
        let prefix = "ORACLE_PASSWORD="
        let assignments = config?.environment?.filter { $0.hasPrefix(prefix) } ?? []
        guard assignments.count == 1, let assignment = assignments.first else { return nil }
        let password = String(assignment.dropFirst(prefix.count))
        return password.isEmpty ? nil : password
    }

    private var hostPort: Int? {
        let databasePort = "1521/tcp"
        let live = networkSettings?.ports?[databasePort] ?? nil
        let configured = hostConfig?.portBindings?[databasePort] ?? nil
        let bindings = live.flatMap { $0.isEmpty ? nil : $0 } ?? configured ?? []
        let ports = Set(bindings.compactMap { Int($0.hostPort) }.filter { (1...65535).contains($0) })
        return ports.count == 1 ? ports.first : nil
    }
}
