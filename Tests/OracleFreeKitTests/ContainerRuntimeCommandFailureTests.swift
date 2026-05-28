import Testing
@testable import OracleFreeKit

struct ContainerRuntimeCommandFailureTests {
    @Test func runtimeOperationsDefineTimeouts() {
        #expect(ContainerRuntimeOperation.listContainers.timeoutNanoseconds == 10_000_000_000)
        #expect(ContainerRuntimeOperation.containerLogs.timeoutNanoseconds == 10_000_000_000)
        #expect(ContainerRuntimeOperation.listMachines.timeoutNanoseconds == 10_000_000_000)
        #expect(ContainerRuntimeOperation.unknown.timeoutNanoseconds == 10_000_000_000)
        #expect(ContainerRuntimeOperation.startContainer.timeoutNanoseconds == 15_000_000_000)
        #expect(ContainerRuntimeOperation.stopContainer.timeoutNanoseconds == 15_000_000_000)
        #expect(ContainerRuntimeOperation.deleteContainer.timeoutNanoseconds == 15_000_000_000)
        #expect(ContainerRuntimeOperation.deleteVolume.timeoutNanoseconds == 15_000_000_000)
        #expect(ContainerRuntimeOperation.startMachine.timeoutNanoseconds == 30_000_000_000)
        #expect(ContainerRuntimeOperation.createContainer.timeoutNanoseconds == 60_000_000_000)
    }

    @Test func commandFailureExplainsTimeouts() {
        let failure = ContainerRuntimeCommandFailure(
            runtimeName: "Podman",
            operation: .listMachines,
            message: "Command timed out after 30 seconds.",
            output: "Command timed out after 30 seconds."
        )

        #expect(failure.errorDescription == "Timed out while trying to load Podman machines with Podman.")
        #expect(failure.commandOutput == "Command timed out after 30 seconds.")
    }

    @Test func commandFailureExplainsPortConflicts() {
        let failure = ContainerRuntimeCommandFailure(
            runtimeName: "Docker",
            operation: .createContainer,
            message: "Error starting userland proxy: listen tcp 0.0.0.0:1521: bind: address already in use"
        )

        #expect(failure.errorDescription == "Port conflict while creating Oracle Database Free. Another process or container is already using the configured host port. Change the host port in Configuration or stop the process using it.")
    }

    @Test func commandFailureExplainsMissingRuntimeCommand() {
        let failure = ContainerRuntimeCommandFailure(
            runtimeName: "Rancher Desktop",
            operation: .listContainers,
            message: "env: nerdctl: No such file or directory"
        )

        #expect(failure.errorDescription == "Unable to find Rancher Desktop's command line tool. Install Rancher Desktop or choose another container runtime.")
    }

    @Test func commandFailureExplainsImagePullFailures() {
        let failure = ContainerRuntimeCommandFailure(
            runtimeName: "Podman",
            operation: .createContainer,
            message: "manifest unknown: requested image not found"
        )

        #expect(failure.errorDescription == "Unable to pull the Oracle Database Free container image. Check the configured image name and your network access.")
    }

    @Test func commandFailureExplainsRuntimeConnectionFailures() {
        let failure = ContainerRuntimeCommandFailure(
            runtimeName: "Podman",
            operation: .listContainers,
            message: "Cannot connect to Podman. Please verify your connection to the Linux system."
        )

        #expect(failure.errorDescription == "Unable to connect to Podman. Make sure Podman is running, then try again.")
    }

    @Test func commandFailureExposesCommandOutputForDialogs() {
        let failure = ContainerRuntimeCommandFailure(
            runtimeName: "Podman",
            operation: .startMachine,
            message: "exit status 125",
            output: """
            Starting machine "podman-machine-default"
            Error: machine could not be started
            """
        )

        #expect(failure.commandOutput == """
        Starting machine "podman-machine-default"
        Error: machine could not be started
        """)
        #expect(RuntimeCommandFailureAlert(failure: failure) == RuntimeCommandFailureAlert(
            title: "Unable to start Podman machine",
            message: """
            Starting machine "podman-machine-default"
            Error: machine could not be started
            """
        ))
    }

    @Test func commandFailureExplainsOperationFailures() {
        let failure = ContainerRuntimeCommandFailure(
            runtimeName: "Docker",
            operation: .stopContainer,
            message: "container is not running"
        )

        #expect(failure.errorDescription == "Unable to stop Oracle Database Free with Docker. Details: container is not running")
    }
}
