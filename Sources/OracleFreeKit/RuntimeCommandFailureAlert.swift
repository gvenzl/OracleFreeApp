public struct RuntimeCommandFailureAlert: Equatable, Sendable {
    public let title: String
    public let message: String

    public init(title: String, message: String) {
        self.title = title
        self.message = message
    }
}

extension RuntimeCommandFailureAlert {
    init(failure: ContainerRuntimeCommandFailure) {
        self.init(
            title: "Unable to \(failure.operation.actionDescription)",
            message: failure.commandOutput
        )
    }
}
