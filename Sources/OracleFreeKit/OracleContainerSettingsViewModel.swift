import Foundation
import Observation

@MainActor
@Observable
public final class OracleContainerSettingsViewModel {
    public private(set) var settings: OracleContainerSettings
    public var warningMessage: String? {
        switch (configurationWarning, debugLoggingWarning) {
        case let (configuration?, logging?): "\(configuration)\n\n\(logging)"
        case let (configuration?, nil): configuration
        case let (nil, logging?): logging
        case (nil, nil): nil
        }
    }

    private let store: OracleContainerSettingsStore
    private let logger: OracleDebugLogger
    private var configurationWarning: String?
    private var debugLoggingWarning: String?
    @ObservationIgnored private var loggingGeneration = 0

    public init(
        store: OracleContainerSettingsStore = OracleContainerSettingsStore(),
        logger: OracleDebugLogger = .shared
    ) {
        self.store = store
        self.logger = logger

        do {
            self.settings = try store.loadSettings()
        } catch {
            self.settings = .default
            self.configurationWarning = Self.warningMessage(
                prefix: "Unable to load container configuration. Defaults are being used.",
                error: error
            )
        }

        configureLogger()
        logSettings("Container settings loaded")
    }

    public func updateSettings(_ settings: OracleContainerSettings) {
        let loggingChanged = self.settings.debugLoggingEnabled != settings.debugLoggingEnabled
        self.settings = settings
        if loggingChanged { configureLogger() }
        logSettings("Container settings updated")

        do {
            try store.save(settings: settings)
            configurationWarning = nil
        } catch {
            configurationWarning = Self.warningMessage(
                prefix: "Unable to save container configuration. Changes may not persist after restart.",
                error: error
            )
        }
    }

    public func clearWarning() {
        configurationWarning = nil
        debugLoggingWarning = nil
    }

    private func configureLogger() {
        loggingGeneration += 1
        let generation = loggingGeneration
        debugLoggingWarning = nil
        logger.configure(isEnabled: settings.debugLoggingEnabled, onWriteFailure: { [weak self] in
            guard let self, self.loggingGeneration == generation else { return }
            self.debugLoggingWarning = "Unable to write the Oracle Free App debug log to Downloads. Check access to Downloads, then turn debug logging off and back on to try again."
        })
    }

    private func logSettings(_ event: StaticString) {
        logger.log(event, metadata: [
            "debugLoggingEnabled": String(settings.debugLoggingEnabled),
            "hostPort": String(settings.hostPort),
            "extraEnvironmentVariableCount": String(settings.extraEnvironmentVariables.count)
        ])
    }

    private static func warningMessage(prefix: String, error: Error) -> String {
        let errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        return "\(prefix) \(errorMessage)"
    }
}
