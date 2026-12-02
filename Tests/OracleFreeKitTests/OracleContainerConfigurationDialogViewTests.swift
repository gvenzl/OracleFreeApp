import SwiftUI
import Testing
@testable import OracleFreeKit

@MainActor
struct OracleContainerConfigurationDialogViewTests {
    @Test func configurationDialogRendersDefaultSettingsFields() {
        let view = OracleContainerConfigurationDialogView(settings: .constant(.default))

        let output = String(describing: view.body)

        #expect(output.contains("Container Configuration"))
        #expect(output.contains("Image"))
        #expect(output.contains("Container Name"))
        #expect(output.contains("Host Port"))
        #expect(output.contains("Volume Name"))
        #expect(output.contains("Password"))
        #expect(output.contains("TextField"))
        #expect(!output.contains("SecureField"))
        #expect(!output.contains("Enable Debug Logging"))
        #expect(output.contains("Extra Environment Variables"))
        #expect(output.contains("Key"))
        #expect(output.contains("Value"))
        #expect(output.contains("Add Variable"))
        #expect(output.contains("Done"))
        #expect(output.contains("Cancel"))
    }

    @Test(arguments: ["", "abc", "1,521", "0", "-1", "65536"])
    func invalidIntermediatePortNeverWritesThroughBinding(_ port: String) {
        var draft = OracleContainerSettingsDraft(settings: .default)
        draft.hostPort = port
        var writes: [OracleContainerSettings] = []
        let settings = Binding(get: { .default }, set: { writes.append($0) })

        #expect(throws: OracleContainerSettingsDraft.ValidationError.invalidHostPort) {
            try draft.commit(to: settings)
        }
        #expect(writes.isEmpty)
        #expect(draft.hostPort == port)
    }

    @Test func dismissingWithoutDoneLeavesSettingsUntouchedAndDoneWritesOnce() throws {
        var current = OracleContainerSettings.default
        var writes = 0
        let settings = Binding(
            get: { current },
            set: { current = $0; writes += 1 }
        )
        do {
            var cancelled = OracleContainerSettingsDraft(settings: settings.wrappedValue)
            cancelled.image = "different"
            cancelled.hostPort = ""
        }
        #expect(writes == 0)
        #expect(current == .default)

        var draft = OracleContainerSettingsDraft(settings: settings.wrappedValue)
        draft.containerName = " scratch "
        draft.hostPort = "65535"
        draft.volumeName = " "
        draft.environmentRows = [.init(name: "app_token", value: "keep this value")]
        current.debugLoggingEnabled = true
        try draft.commit(to: settings)

        #expect(writes == 1)
        #expect(current.containerName == "scratch")
        #expect(current.hostPort == 65535)
        #expect(current.volumeName == "")
        #expect(current.debugLoggingEnabled)
        #expect(current.extraEnvironmentVariables == [.init(name: "APP_TOKEN", value: "keep this value")])
    }

    @Test func draftValidatesRequiredFieldsAndEnvironmentKeys() {
        var draft = OracleContainerSettingsDraft(settings: .default)
        let settings: Binding<OracleContainerSettings> = .constant(.default)
        draft.image = "  "
        #expect(throws: OracleContainerSettingsDraft.ValidationError.missingImage) { try draft.commit(to: settings) }
        draft.image = "oracle-free"
        draft.containerName = ""
        #expect(throws: OracleContainerSettingsDraft.ValidationError.missingContainerName) { try draft.commit(to: settings) }
        draft.containerName = "oracle-free"

        for key in ["", "3APP_TOKEN", "APP TOKEN", "APP=TOKEN"] {
            draft.environmentRows = [.init(name: key, value: "set")]
            #expect(throws: OracleContainerSettingsDraft.ValidationError.invalidEnvironmentKey(row: 1)) {
                try draft.commit(to: settings)
            }
        }
        draft.environmentRows = [.init(name: "oracle_pwd", value: "")]
        #expect(throws: OracleContainerSettingsDraft.ValidationError.reservedEnvironmentKey(row: 1)) {
            try draft.commit(to: settings)
        }
        draft.environmentRows = [.init(name: "APP_KEY", value: ""), .init(name: "app_key", value: "")]
        #expect(throws: OracleContainerSettingsDraft.ValidationError.duplicateEnvironmentKey(row: 2)) {
            try draft.commit(to: settings)
        }
    }

    @Test func draftUppercasesEnvironmentKeysWhileEditing() {
        var row = OracleContainerSettingsDraft.EnvironmentRow(name: "", value: "")

        row.name = "nls_lang"
        #expect(row.name == "NLS_LANG")
        row.name = "app_Token"
        #expect(row.name == "APP_TOKEN")
    }

    @Test func doneIgnoresBlankEnvironmentRowsButKeepsNamedEmptyValues() throws {
        var draft = OracleContainerSettingsDraft(settings: .default)
        draft.environmentRows = [
            .init(name: "", value: ""),
            .init(name: "  ", value: " "),
            .init(name: "app_token", value: "")
        ]
        var current = OracleContainerSettings.default
        try draft.commit(to: Binding(get: { current }, set: { current = $0 }))

        #expect(current.extraEnvironmentVariables == [.init(name: "APP_TOKEN", value: "")])
    }
}
