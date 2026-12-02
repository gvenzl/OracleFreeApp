import Foundation

enum ContainerRuntimeOperation: Equatable, Sendable {
    case listContainers
    case inspectContainer
    case findManagedContainers
    case createContainer
    case startContainer
    case stopContainer
    case deleteContainer
    case deleteVolume
    case containerLogs
    case listMachines
    case inspectMachine
    case listConnections
    case validateAvailability
    case startMachine
    case unknown

    var actionDescription: String {
        switch self {
        case .listContainers:
            return "inspect Oracle Database Free containers"
        case .inspectContainer:
            return "inspect the Oracle Database Free container"
        case .findManagedContainers:
            return "find managed Oracle Database Free containers"
        case .createContainer:
            return "create Oracle Database Free"
        case .startContainer:
            return "start Oracle Database Free"
        case .stopContainer:
            return "stop Oracle Database Free"
        case .deleteContainer:
            return "delete Oracle Database Free"
        case .deleteVolume:
            return "delete Oracle Database Free volume"
        case .containerLogs:
            return "load Oracle Database Free container logs"
        case .listMachines:
            return "load Podman machines"
        case .inspectMachine:
            return "inspect the selected Podman machine"
        case .listConnections:
            return "load Podman connections"
        case .validateAvailability:
            return "check the container runtime backend"
        case .startMachine:
            return "start Podman machine"
        case .unknown:
            return "run container runtime command"
        }
    }

    var timeoutNanoseconds: UInt64 {
        switch self {
        case .createContainer:
            return 60_000_000_000
        case .startMachine:
            return 30_000_000_000
        case .startContainer, .stopContainer, .deleteContainer, .deleteVolume:
            return 15_000_000_000
        case .listContainers, .inspectContainer, .findManagedContainers, .containerLogs, .listMachines,
             .inspectMachine, .listConnections, .validateAvailability, .unknown:
            return 10_000_000_000
        }
    }
}

struct ContainerRuntimeCommandFailure: LocalizedError, Equatable, Sendable {
    let runtimeName: String
    let operation: ContainerRuntimeOperation
    let message: String
    let output: String
    let termination: ContainerRuntimeCommandResult.Termination?

    init(
        runtimeName: String,
        operation: ContainerRuntimeOperation,
        message: String,
        output: String? = nil,
        termination: ContainerRuntimeCommandResult.Termination? = nil
    ) {
        self.runtimeName = runtimeName
        self.operation = operation
        self.message = message
        self.output = output ?? message
        self.termination = termination
    }

    var errorDescription: String? {
        if isMissingRuntimeCommand {
            return "Unable to find \(runtimeName)'s command line tool. Install \(runtimeName) or choose another container runtime."
        }

        if isTimeout {
            return "Timed out while trying to \(operation.actionDescription) with \(runtimeName)."
        }

        if isRuntimeConnectionFailure {
            return "Unable to connect to \(runtimeName). Make sure \(runtimeName) is running, then try again."
        }

        if operation == .createContainer, isPortConflict {
            return "Port conflict while creating Oracle Database Free. Another process or container is already using the configured host port. Change the host port in Configuration or stop the process using it."
        }

        if operation == .createContainer, isImagePullFailure {
            return "Unable to pull the Oracle Database Free container image. Check the configured image name and your network access."
        }

        let trimmedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedMessage.isEmpty else {
            return "Unable to \(operation.actionDescription) with \(runtimeName)."
        }

        return "Unable to \(operation.actionDescription) with \(runtimeName). Details: \(trimmedMessage)"
    }

    var commandOutput: String {
        let trimmedOutput = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedOutput.isEmpty {
            return trimmedOutput
        }

        return errorDescription ?? "No command output was returned."
    }

    private var normalizedMessage: String {
        message.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var isMissingRuntimeCommand: Bool {
        normalizedMessage.contains("no such file or directory")
            || normalizedMessage.contains("command not found")
            || normalizedMessage.contains("executable file not found")
    }

    private var isRuntimeConnectionFailure: Bool {
        normalizedMessage.contains("cannot connect")
            || normalizedMessage.contains("can't connect")
            || normalizedMessage.contains("connection refused")
            || normalizedMessage.contains("is the docker daemon running")
            || normalizedMessage.contains("podman machine")
            || normalizedMessage.contains("docker daemon is not running")
    }

    var isTimeout: Bool {
        if let termination {
            if case .timedOut = termination { return true }
            return false
        }
        return normalizedMessage.hasPrefix("command timed out")
            || normalizedMessage.hasPrefix("command timeout")
    }

    private var isPortConflict: Bool {
        normalizedMessage.contains("address already in use")
            || normalizedMessage.contains("port is already allocated")
            || normalizedMessage.contains("port is already in use")
    }

    private var isImagePullFailure: Bool {
        normalizedMessage.contains("pull access denied")
            || normalizedMessage.contains("manifest unknown")
            || normalizedMessage.contains("requested image not found")
            || normalizedMessage.contains("repository does not exist")
            || normalizedMessage.contains("failed to resolve reference")
            || normalizedMessage.contains("unable to find image")
    }
}

enum ContainerRuntimeDataError: LocalizedError, Equatable, Sendable {
    case invalidRuntimeJSON(context: String)
    case invalidDockerContext
    case inspectionUnsupported
    case podmanMachineRequired
    case podmanConnectionUnverified(machine: String)
    case rancherDesktopRequiresContainerd

    var errorDescription: String? {
        switch self {
        case let .invalidRuntimeJSON(context):
            return "Unable to read \(context). The runtime returned invalid JSON."
        case .invalidDockerContext:
            return "Docker did not report a usable current context. Select a context in Docker and reopen the app."
        case .inspectionUnsupported:
            return "This runtime does not support container inspection."
        case .podmanMachineRequired:
            return "Select and start a Podman machine before managing Oracle Database Free."
        case let .podmanConnectionUnverified(machine):
            return "Unable to verify the active Podman connection for \(machine). Check its connection settings in Podman and try again."
        case .rancherDesktopRequiresContainerd:
            return "Oracle Free App uses nerdctl with Rancher Desktop. Select the containerd engine in Rancher Desktop settings and try again."
        }
    }
}
