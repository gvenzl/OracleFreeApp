import Foundation
import Observation

@MainActor
@Observable
public final class AppViewModel {
    public private(set) var status: RuntimeStatus

    private let runtimeDetector: any ContainerRuntimeDetector

    public init(runtimeDetector: any ContainerRuntimeDetector) {
        self.runtimeDetector = runtimeDetector
        self.status = .loading
    }

    public func loadRuntimes() async {
        OracleDebugLogger.shared.log("App runtime detection requested")
        do {
            let status = try await runtimeDetector.detectInstalledRuntimes()
            self.status = .runtimeAvailability(status)
            OracleDebugLogger.shared.log("App runtime detection succeeded", metadata: [
                "status": String(describing: status)
            ])
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            status = .failed(message: message)
            OracleDebugLogger.shared.log("App runtime detection failed", metadata: [
                "error": message
            ])
        }
    }

    public func executablePaths(for runtime: ContainerRuntimeKind) -> ContainerRuntimeExecutablePaths {
        guard case let .runtimeAvailability(status) = status else {
            OracleDebugLogger.shared.log("Runtime executable paths requested before availability", metadata: [
                "runtime": runtime.displayName
            ])
            return .empty
        }

        let executablePaths = status.executablePaths(for: runtime) ?? .empty
        OracleDebugLogger.shared.log("Runtime executable paths resolved", metadata: [
            "runtime": runtime.displayName,
            "paths": String(describing: executablePaths)
        ])
        return executablePaths
    }
}
