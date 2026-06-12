import Observation

@MainActor
@Observable
public final class RuntimeSelectionViewModel {
    public private(set) var availableRuntimes: [ContainerRuntimeKind]
    public private(set) var selectedRuntime: ContainerRuntimeKind?

    public var selection: ContainerRuntimeSelection? {
        guard let selectedRuntime else {
            return nil
        }

        return ContainerRuntimeSelection(runtime: selectedRuntime)
    }

    public init(
        availableRuntimes: [ContainerRuntimeKind],
        selectedRuntime: ContainerRuntimeKind? = nil
    ) {
        self.availableRuntimes = availableRuntimes
        self.selectedRuntime = selectedRuntime
        OracleDebugLogger.shared.log("Runtime selection view model initialized", metadata: [
            "availableRuntimes": availableRuntimes.map(\.displayName).joined(separator: ","),
            "selectedRuntime": selectedRuntime?.displayName ?? "<none>"
        ])
    }

    public func select(_ runtime: ContainerRuntimeKind) {
        guard availableRuntimes.contains(runtime) else {
            OracleDebugLogger.shared.log("Ignoring unavailable runtime selection", metadata: [
                "runtime": runtime.displayName,
                "availableRuntimes": availableRuntimes.map(\.displayName).joined(separator: ",")
            ])
            return
        }

        selectedRuntime = runtime
        OracleDebugLogger.shared.log("Runtime selected", metadata: [
            "runtime": runtime.displayName
        ])
    }

    public func clearSelection() {
        selectedRuntime = nil
        OracleDebugLogger.shared.log("Runtime selection cleared in view model")
    }

    public func updateAvailableRuntimes(_ availableRuntimes: [ContainerRuntimeKind]) {
        self.availableRuntimes = availableRuntimes

        if let selectedRuntime, !availableRuntimes.contains(selectedRuntime) {
            self.selectedRuntime = nil
            OracleDebugLogger.shared.log("Runtime selection cleared because it is no longer available", metadata: [
                "previousRuntime": selectedRuntime.displayName,
                "availableRuntimes": availableRuntimes.map(\.displayName).joined(separator: ",")
            ])
        } else {
            OracleDebugLogger.shared.log("Available runtimes updated", metadata: [
                "availableRuntimes": availableRuntimes.map(\.displayName).joined(separator: ","),
                "selectedRuntime": selectedRuntime?.displayName ?? "<none>"
            ])
        }
    }
}
