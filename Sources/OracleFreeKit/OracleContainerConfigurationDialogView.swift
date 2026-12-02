import AppKit
import SwiftUI

public enum OracleFreeWindowID {
    public static let main = "oracle-free-main"
}

public struct OracleContainerConfigurationDialogView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding private var settings: OracleContainerSettings
    @State private var draft: OracleContainerSettingsDraft
    @State private var validationError: OracleContainerSettingsDraft.ValidationError?
    @State private var visibleScreenSize: CGSize?

    public init(settings: Binding<OracleContainerSettings>) {
        self._settings = settings
        self._draft = State(initialValue: OracleContainerSettingsDraft(settings: settings.wrappedValue))
    }

    public var body: some View {
        let screenSize = visibleScreenSize ?? NSScreen.main?.visibleFrame.size
            ?? CGSize(width: 1_024, height: 768)
        let formSize = CGSize(
            width: min(488, max(1, screenSize.width - OracleFreeWindowConfiguration.screenMargin - 32)),
            height: max(1, screenSize.height - OracleFreeWindowConfiguration.screenMargin - 100)
        )

        VStack(alignment: .leading, spacing: 16) {
            Text("Container Configuration")
                .font(.headline)

            OracleFreeBoundedScrollView(maximumSize: formSize) {
                VStack(alignment: .leading, spacing: 16) {
                    settingsFields
                    environmentFields
                }
                .frame(width: formSize.width, alignment: .leading)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Done", action: applyDraft)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: formSize.width)
        .padding(16)
        .background(OracleFreeWindowProbe(onScreenSizeChange: { visibleScreenSize = $0 }))
        .alert(
            "Check Container Configuration",
            isPresented: Binding(
                get: { validationError != nil },
                set: { if !$0 { validationError = nil } }
            )
        ) {
            Button("OK") { validationError = nil }
        } message: {
            Text(validationError?.localizedDescription ?? "")
        }
    }

    private var settingsFields: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
            GridRow {
                Text("Image")
                TextField("Image", text: $draft.image)
            }
            GridRow {
                Text("Container Name")
                TextField("Container Name", text: $draft.containerName)
            }
            GridRow {
                Text("Host Port")
                TextField("Host Port", text: $draft.hostPort)
                    .frame(width: 96)
            }
            GridRow {
                Text("Volume Name")
                TextField("Volume Name", text: $draft.volumeName)
            }
            GridRow {
                Text("Password")
                TextField("Password", text: $draft.password)
            }
        }
        .textFieldStyle(.roundedBorder)
    }

    private var environmentFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Extra Environment Variables")

            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                GridRow {
                    Text("Key")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("Value")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("")
                }

                ForEach($draft.environmentRows) { $row in
                    GridRow {
                        TextField("Key", text: $row.name)
                        TextField("Value", text: $row.value)
                        Button {
                            let rowID = row.id
                            draft.environmentRows.removeAll { $0.id == rowID }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove Environment Variable")
                    }
                }
            }
            .textFieldStyle(.roundedBorder)

            Button("Add Variable") {
                draft.environmentRows.append(.init(name: "", value: ""))
            }
        }
    }

    private func applyDraft() {
        do {
            try draft.commit(to: $settings)
            dismiss()
        } catch {
            validationError = error
        }
    }
}

extension OracleContainerSettingsDraft {
    @MainActor
    func commit(to settings: Binding<OracleContainerSettings>) throws(ValidationError) {
        settings.wrappedValue = try validatedSettings(debugLoggingEnabled: settings.wrappedValue.debugLoggingEnabled)
    }
}
