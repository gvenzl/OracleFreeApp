import Foundation
import Observation
import Testing
@testable import OracleFreeKit

@MainActor
struct OracleContainerSettingsViewModelTests {
    @Test func settingsViewModelFallsBackToDefaultsAndReportsLoadFailure() throws {
        let fileURL = temporarySettingsFileURL()
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("not-json".utf8).write(to: fileURL)

        let viewModel = OracleContainerSettingsViewModel(
            store: OracleContainerSettingsStore(settingsFileURL: fileURL)
        )

        #expect(viewModel.settings == .default)
        #expect(viewModel.warningMessage?.contains("Unable to load container configuration") == true)
    }

    @Test func settingsViewModelReportsSaveFailure() throws {
        let directoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
        let viewModel = OracleContainerSettingsViewModel(
            store: OracleContainerSettingsStore(settingsFileURL: directoryURL)
        )

        var settings = OracleContainerSettings.default
        settings.containerName = "new-name"
        viewModel.updateSettings(settings)

        #expect(viewModel.settings == settings)
        #expect(viewModel.warningMessage?.contains("Unable to save container configuration") == true)
    }

    @Test(.timeLimit(.minutes(1))) func settingsViewModelSurfacesLogWriteFailureThroughExistingWarning() async throws {
        let fileURL = temporarySettingsFileURL()
        let store = OracleContainerSettingsStore(settingsFileURL: fileURL)
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }
        try store.save(settings: .default)

        // A settings file cannot also be the Downloads directory.
        let logger = OracleDebugLogger(logFileURL: fileURL.appendingPathComponent("debug.log"))
        let viewModel = OracleContainerSettingsViewModel(store: store, logger: logger)
        var enabled = viewModel.settings
        enabled.debugLoggingEnabled = true
        viewModel.updateSettings(enabled)
        logger.flush()

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            withObservationTracking {
                _ = viewModel.warningMessage
            } onChange: {
                continuation.resume()
            }
        }

        #expect(viewModel.warningMessage?.contains("Downloads") == true)
        #expect(viewModel.settings.debugLoggingEnabled)
        #expect(try store.loadSettings() == enabled)
        viewModel.clearWarning()
        #expect(viewModel.warningMessage == nil)
    }

    @Test func settingsViewModelClearsWarningAfterSuccessfulSave() throws {
        let fileURL = temporarySettingsFileURL()
        let viewModel = OracleContainerSettingsViewModel(
            store: OracleContainerSettingsStore(settingsFileURL: fileURL)
        )

        viewModel.updateSettings(.default)

        #expect(viewModel.warningMessage == nil)
        #expect(try OracleContainerSettingsStore(settingsFileURL: fileURL).loadSettings() == .default)
    }

    private func temporarySettingsFileURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("container-settings.json")
    }
}
