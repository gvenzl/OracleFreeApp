import Foundation
import Observation

@MainActor
@Observable
public final class OracleContainerSettingsViewModel {
    public private(set) var settings: OracleContainerSettings
    public private(set) var warningMessage: String?

    private let store: OracleContainerSettingsStore

    public init(store: OracleContainerSettingsStore = OracleContainerSettingsStore()) {
        self.store = store

        do {
            self.settings = try store.loadSettings()
            self.warningMessage = nil
        } catch {
            self.settings = .default
            self.warningMessage = Self.warningMessage(
                prefix: "Unable to load container configuration. Defaults are being used.",
                error: error
            )
        }

        OracleDebugLogger.shared.configure(isEnabled: settings.debugLoggingEnabled)
        OracleDebugLogger.shared.log("Container settings loaded", metadata: [
            "debugLoggingEnabled": String(settings.debugLoggingEnabled),
            "image": settings.image,
            "containerName": settings.containerName,
            "hostPort": String(settings.hostPort),
            "volumeName": settings.volumeName.isEmpty ? "<empty>" : settings.volumeName,
            "extraEnvironmentVariableCount": String(settings.extraEnvironmentVariables.count)
        ])
    }

    public func updateSettings(_ settings: OracleContainerSettings) {
        self.settings = settings
        OracleDebugLogger.shared.configure(isEnabled: settings.debugLoggingEnabled)
        OracleDebugLogger.shared.log("Container settings updated", metadata: [
            "debugLoggingEnabled": String(settings.debugLoggingEnabled),
            "image": settings.image,
            "containerName": settings.containerName,
            "hostPort": String(settings.hostPort),
            "volumeName": settings.volumeName.isEmpty ? "<empty>" : settings.volumeName,
            "extraEnvironmentVariableCount": String(settings.extraEnvironmentVariables.count)
        ])

        do {
            try store.save(settings: settings)
            warningMessage = nil
        } catch {
            warningMessage = Self.warningMessage(
                prefix: "Unable to save container configuration. Changes may not persist after restart.",
                error: error
            )
        }
    }

    public func clearWarning() {
        warningMessage = nil
    }

    private static func warningMessage(prefix: String, error: Error) -> String {
        let errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        return "\(prefix) \(errorMessage)"
    }
}
