import AppKit
import SwiftUI

@MainActor
public protocol OracleInstanceViewing: AnyObject {
    var status: OracleInstanceStatus { get }
    var containerLogs: String? { get }
    var commandFailureAlert: RuntimeCommandFailureAlert? { get }
    var isLoading: Bool { get }
    var isCreating: Bool { get }
    var isMutating: Bool { get }
    var readinessExpired: Bool { get }
    var operationWarning: String? { get }
    var legacyAdoptionCandidate: OracleLegacyAdoptionCandidate? { get }
    var containerSettings: OracleContainerSettings { get set }
    func loadStatus() async
    func createInstance() async
    func adoptLegacyInstance(_ candidate: OracleLegacyAdoptionCandidate) async
    func startInstance() async
    func stopInstance() async
    func deleteInstance(preservesVolume: Bool) async
    func clearCommandFailureAlert()
}

public extension OracleInstanceViewing {
    var commandFailureAlert: RuntimeCommandFailureAlert? { nil }
    var isLoading: Bool { false }
    var isCreating: Bool { false }
    var isMutating: Bool { false }
    var readinessExpired: Bool { false }
    var operationWarning: String? { nil }
    var legacyAdoptionCandidate: OracleLegacyAdoptionCandidate? { nil }

    func loadStatus() async {}

    func adoptLegacyInstance(_ candidate: OracleLegacyAdoptionCandidate) async {}

    func clearCommandFailureAlert() {}
}

public struct OracleInstanceView<ViewModel: OracleInstanceViewing>: View {
    private let viewModel: ViewModel
    @State private var showsDeleteConfirmation = false
    @State private var preservesVolumeOnDelete = true
    @State private var deleteTarget: OracleInstanceTarget?
    @State private var adoptionTarget: OracleLegacyAdoptionCandidate?
    private let openConfiguration: @MainActor () -> Void

    public init(
        viewModel: ViewModel,
        openConfiguration: @escaping @MainActor () -> Void = {}
    ) {
        self.viewModel = viewModel
        self.openConfiguration = openConfiguration
    }

    @ViewBuilder
    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if viewModel.isLoading, !viewModel.isCreating {
                ProgressView("Checking container status")
            } else if viewModel.isCreating {
                creatingContent
            } else {
                statusContent.disabled(viewModel.isMutating)
                if viewModel.isMutating {
                    ProgressView(viewModel.legacyAdoptionCandidate == nil ? "Updating container" : "Verifying container")
                }
            }
            if let warning = viewModel.operationWarning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
            .sheet(item: $adoptionTarget) { candidate in
                adoptionConfirmation(candidate)
            }
            .sheet(isPresented: $showsDeleteConfirmation) {
                DeleteOracleInstanceDialogView(
                    volumeName: deleteTarget?.volumeName ?? "",
                    preservesVolume: $preservesVolumeOnDelete,
                    onCancel: {
                        showsDeleteConfirmation = false
                    },
                    onDelete: { preservesVolume in
                        showsDeleteConfirmation = false
                        let confirmedTarget = deleteTarget
                        Task {
                            guard let confirmedTarget, viewModel.status.details?.target == confirmedTarget else { return }
                            await viewModel.deleteInstance(preservesVolume: preservesVolume)
                        }
                    }
                )
            }
            .alert(
                commandFailureAlertTitle,
                isPresented: Binding {
                    viewModel.commandFailureAlert != nil
                } set: { isPresented in
                    if !isPresented {
                        viewModel.clearCommandFailureAlert()
                    }
                }
            ) {
                Button("OK") {
                    viewModel.clearCommandFailureAlert()
                }
            } message: {
                Text(viewModel.commandFailureAlert?.message ?? "")
            }
    }

    private var commandFailureAlertTitle: String {
        viewModel.commandFailureAlert?.title ?? "Runtime command failed"
    }

    private func showDeleteConfirmation(target: OracleInstanceTarget) {
        deleteTarget = target
        preservesVolumeOnDelete = true
        showsDeleteConfirmation = true
    }

    private var creatingContent: some View {
        ProgressView("Oracle Database Free is being created")
    }

    @ViewBuilder
    private var statusContent: some View {
        if let candidate = viewModel.legacyAdoptionCandidate {
            legacyAdoptionContent(candidate)
        } else {
            lifecycleContent
        }
    }

    @ViewBuilder
    private var lifecycleContent: some View {
        switch viewModel.status {
        case .missing:
            VStack(alignment: .leading, spacing: 12) {
                Text("Oracle Database Free container has not been created yet")
                HStack {
                    Button("Create Oracle Database Free") {
                        Task {
                            await viewModel.createInstance()
                        }
                    }
                    Button("Configuration") {
                        openConfiguration()
                    }
                }
            }
        case .creating:
            creatingContent
        case let .stopped(details):
            VStack(alignment: .leading, spacing: 12) {
                containerDetailsBox(
                    details,
                    trafficLight: .stopped,
                    stateMessage: viewModel.status.containerStateMessage
                )
                Button("Start Oracle Database Free") {
                    Task {
                        await viewModel.startInstance()
                    }
                }
                deleteButton(target: details.target)
            }
        case let .running(details):
            VStack(alignment: .leading, spacing: 12) {
                if viewModel.readinessExpired {
                    Text("Oracle Database Free is running, but readiness could not be confirmed.")
                    refreshStatusButton
                } else {
                    Text("Oracle Database Free is starting")
                    ProgressView()
                }
                containerDetailsBox(details, trafficLight: .starting)
                containerLogsView()
                Button("Stop Oracle Database Free") {
                    Task {
                        await viewModel.stopInstance()
                    }
                }
            }
        case let .ready(details):
            VStack(alignment: .leading, spacing: 12) {
                containerDetailsBox(
                    details,
                    trafficLight: .running,
                    stateMessage: viewModel.status.containerStateMessage
                )
                if let connectionInfo = details.connectionInfo {
                    connectionDetailsView(connectionInfo)
                }
                Button("Stop Oracle Database Free") {
                    Task {
                        await viewModel.stopInstance()
                    }
                }
                deleteButton(target: details.target)
            }
        case let .failed(message):
            VStack(alignment: .leading, spacing: 12) {
                Text("Oracle Database Free failed")
                Text(message)
                containerLogsView()
                refreshStatusButton
            }
        }
    }

    private func legacyAdoptionContent(_ candidate: OracleLegacyAdoptionCandidate) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Existing Oracle Database Free container")
                .font(.headline)
            Text("Oracle Free App has not been approved to manage this container.")
            VStack(alignment: .leading, spacing: 4) {
                Text("Name: \(candidate.target.name)")
                Text("Image: \(candidate.image)")
                Text("Container ID: \(candidate.id)")
                Text("Data volume: \(displayVolumeName(for: candidate.target.volumeName))")
                if let port = candidate.hostPort {
                    Text("Published port: \(port)")
                } else {
                    Text("Published port: Not verified")
                }
            }
            .textSelection(.enabled)
            HStack {
                Button("Review Adoption") { adoptionTarget = candidate }
                Button("Configuration", action: openConfiguration)
                refreshStatusButton
            }
        }
    }

    private func adoptionConfirmation(_ candidate: OracleLegacyAdoptionCandidate) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Manage \(candidate.target.name) for this session?")
                .font(.headline)
            Text("Confirming does not change the container or its data. It allows Oracle Free App to start, stop, or delete this container later in this runtime session.")
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { adoptionTarget = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Manage for This Session") {
                    adoptionTarget = nil
                    Task { await viewModel.adoptLegacyInstance(candidate) }
                }
            }
        }
        .padding()
        .frame(width: 420)
    }

    private var refreshStatusButton: some View {
        Button("Check Status") {
            Task { await viewModel.loadStatus() }
        }
    }

    private func deleteButton(target: OracleInstanceTarget) -> some View {
        Button("Delete Oracle Database Free", role: .destructive) {
            showDeleteConfirmation(target: target)
        }
    }

    private func connectionDetailsView(_ connectionInfo: OracleConnectionInfo) -> some View {
        let connectionString = connectionInfo.connectionString

        return GroupBox("Connection Details") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 24) {
                    VStack(alignment: .leading, spacing: 8) {
                        connectionDetailRow(title: "Host", value: connectionInfo.host)
                        connectionDetailRow(title: "Port", value: String(connectionInfo.port))
                        connectionDetailRow(title: "Service", value: connectionInfo.serviceName)
                    }
                    connectionDetailRow(title: "Username", value: connectionInfo.username)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Configured Initial Password")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(connectionInfo.configuredInitialPassword ?? "Unknown")
                    Text("The current database password has not been verified.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    Text(connectionInfo.configuredInitialPassword == nil
                         ? "Connect String" : "Connect String (with initial password)")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(connectionString)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        Button {
                            copyConnectionString(connectionString)
                        } label: {
                            Label("Copy", systemImage: "doc.on.doc")
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .textSelection(.enabled)
    }

    private func connectionDetailRow(title: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .foregroundStyle(.secondary)
                .frame(width: 78, alignment: .leading)
            Text(value)
                .textSelection(.enabled)
        }
    }

    private func copyConnectionString(_ connectionString: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(connectionString, forType: .string)
    }

    private func containerDetailsBox(
        _ details: OracleContainerDetails,
        trafficLight: OracleContainerTrafficLight,
        stateMessage: String? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                OracleFreeAppIconView(size: 42)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Container")
                    Text(details.containerName)
                        .foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(trafficLight.color)
                            .frame(width: 10, height: 10)
                            .overlay(
                                Circle()
                                    .stroke(.primary.opacity(0.25), lineWidth: 0.5)
                            )
                        Text(trafficLight.title)
                    }
                    if let stateMessage {
                        Text(stateMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Container state: \(trafficLight.title)")
            Text("Name: \(details.containerName)")
            Text("Image: \(details.image)")
            if let hostPort = details.hostPort {
                Text(verbatim: "Port: \(hostPort):\(details.databasePort)")
            } else {
                Text("Port: No published database port verified")
            }
            Text("Volume: \(displayVolumeName(for: details.volumeName))")
            Text("Con State: \(details.state)")
            Text("Con status: \(details.status)")
        }
        .padding(12)
        .background(.background)
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(.separator, lineWidth: 1)
        )
    }

    private func displayVolumeName(for volumeName: String?) -> String {
        let trimmedVolumeName = volumeName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmedVolumeName.isEmpty ? "No volume defined" : trimmedVolumeName
    }

    @ViewBuilder
    private func containerLogsView() -> some View {
        if let logs = viewModel.containerLogs?.trimmingCharacters(in: .whitespacesAndNewlines),
           !logs.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Container Logs")
                ScrollView {
                    Text(logs)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 80, maxHeight: 180)
            }
        }
    }
}

extension OracleInstanceViewModel: OracleInstanceViewing {}

struct DeleteOracleInstanceDialogView: View {
    let volumeName: String
    @Binding var preservesVolume: Bool
    let onCancel: @MainActor () -> Void
    let onDelete: @MainActor (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Delete Oracle Database Free?")
                .font(.headline)

            Text(deleteMessage)
                .foregroundStyle(.secondary)

            if hasNamedVolume {
                Toggle("Preserve volume \(trimmedVolumeName)", isOn: $preservesVolume)
            }

            HStack {
                Spacer()
                Button("Cancel") {
                    onCancel()
                }
                Button("Delete Oracle Database Free", role: .destructive) {
                    onDelete(preservesVolume)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: 420)
    }

    private var deleteMessage: String {
        if hasNamedVolume {
            return "This removes the container. Uncheck Preserve volume to also remove its mounted volume, if no other container uses it."
        }

        return "This removes the container. No named data volume was verified for removal."
    }

    private var hasNamedVolume: Bool {
        !trimmedVolumeName.isEmpty
    }

    private var trimmedVolumeName: String {
        volumeName.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct OracleContainerTrafficLightRGB: Equatable {
    let red: Double
    let green: Double
    let blue: Double

    var color: Color {
        Color(red: red, green: green, blue: blue)
    }
}

enum OracleContainerTrafficLight {
    case stopped
    case starting
    case running

    var title: String {
        switch self {
        case .stopped:
            return "Stopped"
        case .starting:
            return "Starting"
        case .running:
            return "Running"
        }
    }

    var color: Color {
        rgb.color
    }

    var rgb: OracleContainerTrafficLightRGB {
        switch self {
        case .stopped:
            return OracleContainerTrafficLightRGB(red: 1.0, green: 95.0 / 255.0, blue: 87.0 / 255.0)
        case .starting:
            return OracleContainerTrafficLightRGB(red: 1.0, green: 189.0 / 255.0, blue: 46.0 / 255.0)
        case .running:
            return OracleContainerTrafficLightRGB(red: 40.0 / 255.0, green: 200.0 / 255.0, blue: 64.0 / 255.0)
        }
    }
}

private struct OracleFreeAppIconView: View {
    let size: CGFloat

    @ViewBuilder
    var body: some View {
        if let image = OracleFreeAppIconResource.image {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
                .accessibilityLabel("Oracle Free App icon")
        } else {
            Image(systemName: "externaldrive.connected.to.line.below")
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
                .foregroundStyle(.red)
                .accessibilityLabel("Oracle Free App icon")
        }
    }
}
