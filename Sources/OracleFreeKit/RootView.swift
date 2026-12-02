import SwiftUI

public struct RootView<OracleViewModel: OracleInstanceViewing>: View {
    private let appViewModel: AppViewModel
    private let selectionViewModel: MachineSelectionViewModel
    private let runtimeSelectionViewModel: RuntimeSelectionViewModel
    private let oracleInstanceViewModel: OracleViewModel?
    private let activationError: String?
    private let canChangeRuntime: Bool
    private let openConfiguration: @MainActor () -> Void
    @Binding private var debugLoggingEnabled: Bool

    public init(
        appViewModel: AppViewModel,
        selectionViewModel: MachineSelectionViewModel,
        runtimeSelectionViewModel: RuntimeSelectionViewModel,
        oracleInstanceViewModel: OracleViewModel?,
        activationError: String? = nil,
        canChangeRuntime: Bool = true,
        debugLoggingEnabled: Binding<Bool> = .constant(false),
        openConfiguration: @escaping @MainActor () -> Void = {}
    ) {
        self.appViewModel = appViewModel
        self.selectionViewModel = selectionViewModel
        self.runtimeSelectionViewModel = runtimeSelectionViewModel
        self.oracleInstanceViewModel = oracleInstanceViewModel
        self.activationError = activationError
        self.canChangeRuntime = canChangeRuntime
        self._debugLoggingEnabled = debugLoggingEnabled
        self.openConfiguration = openConfiguration
    }

    @ViewBuilder
    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Enable Debug Logging", isOn: $debugLoggingEnabled)
                .help("Write debug logs to Downloads")

            content
        }
        .padding()
    }

    @ViewBuilder
    private var content: some View {
        switch appViewModel.status {
        case .loading:
            Text("Loading runtimes")
        case let .failed(message):
            VStack(alignment: .leading, spacing: 12) {
                Text("Runtime unavailable")
                Text(message)
            }
        case let .runtimeAvailability(status):
            runtimeAvailabilityView(for: status)
        }
    }

    @ViewBuilder
    private func runtimeAvailabilityView(for status: ContainerRuntimeInstallationStatus) -> some View {
        switch status {
        case .noSupportedRuntimeInstalled:
            VStack(alignment: .leading, spacing: 12) {
                Text("No supported container runtime found")
                Text("Install Docker, Podman, or Rancher Desktop, then try again.")
            }
        case let .oneRuntimeAvailable(runtime, _):
            selectedRuntimeView(for: runtime, canChangeRuntime: false)
        case .multipleRuntimesAvailable:
            if let runtime = runtimeSelectionViewModel.selectedRuntime {
                selectedRuntimeView(for: runtime, canChangeRuntime: true)
            } else {
                RuntimeSelectionView(viewModel: runtimeSelectionViewModel)
            }
        }
    }

    @ViewBuilder
    private func selectedRuntimeView(
        for runtime: ContainerRuntimeKind,
        canChangeRuntime: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            runtimeHeader(for: runtime, canChangeRuntime: canChangeRuntime)

            switch runtime {
            case .podman:
                podmanRuntimeView()
            case .docker, .rancherDesktop:
                instanceContent
            }
        }
    }

    private func runtimeHeader(
        for runtime: ContainerRuntimeKind,
        canChangeRuntime: Bool
    ) -> some View {
        HStack {
            Text("Runtime: \(runtime.displayName)")
            Spacer()
            if canChangeRuntime {
                Button("Change") {
                    runtimeSelectionViewModel.clearSelection()
                }
                .disabled(!self.canChangeRuntime)
            }
        }
    }

    @ViewBuilder
    private func podmanRuntimeView() -> some View {
        switch selectionViewModel.status {
        case let .selected(machine):
            instanceContent
            .task(id: machine.id) {
                await selectionViewModel.monitorSelectedMachineStatus()
            }
        default:
            PodmanMachineReadinessView(viewModel: selectionViewModel)
        }
    }

    @ViewBuilder
    private var instanceContent: some View {
        if let oracleInstanceViewModel {
            OracleInstanceView(viewModel: oracleInstanceViewModel, openConfiguration: openConfiguration)
                .id(ObjectIdentifier(oracleInstanceViewModel))
        } else if let activationError {
            Text(activationError)
        } else {
            ProgressView("Connecting to runtime")
        }
    }
}
