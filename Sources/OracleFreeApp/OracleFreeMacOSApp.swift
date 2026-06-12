import AppKit
import SwiftUI
import OracleFreeKit

@main
struct OracleFreeMacOSApp: App {
    @NSApplicationDelegateAdaptor(OracleFreeApplicationDelegate.self) private var appDelegate
    @State private var appViewModel = AppViewModel(runtimeDetector: DefaultContainerRuntimeDetector())
    @State private var selectionViewModel = MachineSelectionViewModel()
    @State private var runtimeSelectionViewModel = RuntimeSelectionViewModel(availableRuntimes: ContainerRuntimeKind.allCases)
    @State private var containerSettingsViewModel: OracleContainerSettingsViewModel
    @State private var oracleInstanceViewModel: OracleInstanceViewModel
    @State private var showsConfigurationDialog = false
    @State private var selectedRuntimeGeneration = 0

    private static let runtimeFactory = DefaultContainerRuntimeFactory()

    init() {
        let containerSettingsViewModel = OracleContainerSettingsViewModel()
        self._containerSettingsViewModel = State(initialValue: containerSettingsViewModel)
        self._oracleInstanceViewModel = State(initialValue: Self.makeOracleInstanceViewModel(
            for: .podman,
            containerSettings: containerSettingsViewModel.settings
        ))
    }

    var body: some Scene {
        WindowGroup(OracleFreeAppMetadata.displayName, id: OracleFreeWindowID.main) {
            RootView(
                appViewModel: appViewModel,
                selectionViewModel: selectionViewModel,
                runtimeSelectionViewModel: runtimeSelectionViewModel,
                oracleInstanceViewModel: oracleInstanceViewModel,
                debugLoggingEnabled: Binding {
                    containerSettingsViewModel.settings.debugLoggingEnabled
                } set: { isEnabled in
                    var settings = containerSettingsViewModel.settings
                    settings.debugLoggingEnabled = isEnabled
                    containerSettingsViewModel.updateSettings(settings)
                },
                openConfiguration: {
                    showsConfigurationDialog = true
                }
            )
            .oracleFreeDynamicWindowSizing()
            .sheet(isPresented: $showsConfigurationDialog) {
                OracleContainerConfigurationDialogView(
                    settings: Binding {
                        containerSettingsViewModel.settings
                    } set: { settings in
                        containerSettingsViewModel.updateSettings(settings)
                        oracleInstanceViewModel.containerSettings = containerSettingsViewModel.settings
                    }
                )
            }
            .alert(
                "Configuration Warning",
                isPresented: Binding {
                    containerSettingsViewModel.warningMessage != nil
                } set: { isPresented in
                    if !isPresented {
                        containerSettingsViewModel.clearWarning()
                    }
                }
            ) {
                Button("OK") {
                    containerSettingsViewModel.clearWarning()
                }
            } message: {
                Text(containerSettingsViewModel.warningMessage ?? "")
            }
            .task {
                OracleDebugLogger.shared.log("App startup task started")
                configureShutdownHandler()
                await appViewModel.loadRuntimes()
                if let runtimeConfiguration = configureRuntimeAfterDetection() {
                    await loadOracleStatusIfRuntimeIsReady(
                        runtimeConfiguration.runtime,
                        generation: runtimeConfiguration.generation
                    )
                }
            }
            .onChange(of: runtimeSelectionViewModel.selectedRuntime) { _, selectedRuntime in
                guard let selectedRuntime else {
                    OracleDebugLogger.shared.log("Runtime selection cleared")
                    return
                }

                let generation = configureRuntime(selectedRuntime)
                Task {
                    await loadOracleStatusIfRuntimeIsReady(selectedRuntime, generation: generation)
                }
            }
        }
        .defaultSize(
            width: OracleFreeWindowConfiguration.defaultWidth,
            height: OracleFreeWindowConfiguration.defaultHeight
        )
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About \(OracleFreeAppMetadata.displayName)") {
                    OracleFreeAppInfoDialog.show()
                }
            }
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .saveItem) {}
            CommandGroup(replacing: .importExport) {}
            CommandGroup(replacing: .printItem) {}
            CommandGroup(replacing: .undoRedo) {}
            CommandGroup(replacing: .pasteboard) {}
            CommandGroup(replacing: .textEditing) {}
            CommandGroup(replacing: .textFormatting) {}
            CommandGroup(replacing: .help) {
                Button("\(OracleFreeAppMetadata.displayName) Help") {
                    OracleFreeAppInfoDialog.show()
                }
            }
        }

        MenuBarExtra {
            OracleFreeMenuBarView(
                viewModel: oracleInstanceViewModel,
                openConfiguration: {
                    showsConfigurationDialog = true
                }
            )
        } label: {
            OracleFreeMenuBarIcon()
        }
        .menuBarExtraStyle(.menu)
    }

    private func configureRuntimeAfterDetection() -> (runtime: ContainerRuntimeKind, generation: Int)? {
        guard case let .runtimeAvailability(runtimeAvailability) = appViewModel.status else {
            return nil
        }

        switch runtimeAvailability {
        case let .oneRuntimeAvailable(runtime, _):
            runtimeSelectionViewModel.updateAvailableRuntimes([runtime])
            let generation = configureRuntime(runtime)
            return (runtime, generation)
        case let .multipleRuntimesAvailable(availableRuntimes, _):
            runtimeSelectionViewModel.updateAvailableRuntimes(availableRuntimes)
            if let selectedRuntime = runtimeSelectionViewModel.selectedRuntime {
                let generation = configureRuntime(selectedRuntime)
                return (selectedRuntime, generation)
            }
        case .noSupportedRuntimeInstalled:
            runtimeSelectionViewModel.updateAvailableRuntimes([])
            return nil
        }

        return nil
    }

    private func configureRuntime(_ runtime: ContainerRuntimeKind) -> Int {
        selectedRuntimeGeneration += 1
        let generation = selectedRuntimeGeneration
        OracleDebugLogger.shared.log("Configuring selected runtime", metadata: [
            "runtime": runtime.displayName,
            "generation": String(generation)
        ])
        let containerRuntime = Self.runtimeFactory.makeRuntime(
            for: runtime,
            executablePaths: appViewModel.executablePaths(for: runtime)
        )
        let containerSettings = oracleInstanceViewModel.containerSettings
        oracleInstanceViewModel = OracleInstanceViewModel(
            service: OracleInstanceService(runtime: containerRuntime),
            containerSettings: containerSettings
        )
        configureShutdownHandler()

        if let podmanRuntime = containerRuntime as? any PodmanRuntime {
            let oracleInstanceViewModel = oracleInstanceViewModel
            selectionViewModel.configure(runtime: podmanRuntime) { _ in
                guard generation == selectedRuntimeGeneration else {
                    OracleDebugLogger.shared.log("Ignoring stale Podman machine ready callback", metadata: [
                        "generation": String(generation),
                        "currentGeneration": String(selectedRuntimeGeneration)
                    ])
                    return
                }

                Task {
                    await oracleInstanceViewModel.loadStatus()
                }
            }
            Task {
                await selectionViewModel.loadMachines()
            }
        } else {
            selectionViewModel.reset()
        }

        return generation
    }

    private func loadOracleStatusIfRuntimeIsReady(_ runtime: ContainerRuntimeKind, generation: Int) async {
        guard generation == selectedRuntimeGeneration else {
            OracleDebugLogger.shared.log("Skipping stale runtime status load", metadata: [
                "runtime": runtime.displayName,
                "generation": String(generation),
                "currentGeneration": String(selectedRuntimeGeneration)
            ])
            return
        }

        switch runtime {
        case .docker, .rancherDesktop:
            OracleDebugLogger.shared.log("Loading Oracle status for non-Podman runtime", metadata: [
                "runtime": runtime.displayName,
                "generation": String(generation)
            ])
            await oracleInstanceViewModel.loadStatus()
        case .podman:
            guard case .selected = selectionViewModel.status else {
                OracleDebugLogger.shared.log("Deferring Oracle status load until Podman machine is selected", metadata: [
                    "generation": String(generation),
                    "machineStatus": String(describing: selectionViewModel.status)
                ])
                return
            }
            OracleDebugLogger.shared.log("Loading Oracle status for selected Podman machine", metadata: [
                "generation": String(generation)
            ])
            await oracleInstanceViewModel.loadStatus()
        }
    }

    private static func makeOracleInstanceViewModel(
        for runtime: ContainerRuntimeKind,
        containerSettings: OracleContainerSettings
    ) -> OracleInstanceViewModel {
        OracleInstanceViewModel(
            service: OracleInstanceService(
                runtime: runtimeFactory.makeRuntime(for: runtime)
            ),
            containerSettings: containerSettings
        )
    }

    private func configureShutdownHandler() {
        let oracleInstanceViewModel = oracleInstanceViewModel
        appDelegate.shutdownHandler = {
            OracleDebugLogger.shared.log("Shutdown handler stopping Oracle instance")
            await oracleInstanceViewModel.stopInstanceBeforeTermination()
        }
    }
}

@MainActor
private enum OracleFreeAppInfoDialog {
    static func show() {
        let alert = NSAlert()
        alert.messageText = OracleFreeAppMetadata.displayName
        alert.informativeText = """
        By: \(OracleFreeAppMetadata.author)
        Version: \(OracleFreeAppMetadata.version)
        """
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}

@MainActor
final class OracleFreeApplicationDelegate: NSObject, NSApplicationDelegate {
    var shutdownHandler: (() async -> Void)?

    private var terminationIsInProgress = false
    private var keyDownMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        installTextEditingShortcutMonitor()
        removeUnsupportedTopLevelMenus()
    }

    func applicationDidUpdate(_ notification: Notification) {
        removeUnsupportedTopLevelMenus()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminationIsInProgress else {
            return .terminateNow
        }

        terminationIsInProgress = true

        guard let shutdownHandler else {
            return .terminateNow
        }

        Task { @MainActor in
            await shutdownHandler()
            sender.reply(toApplicationShouldTerminate: true)
        }

        return .terminateLater
    }

    private func removeMenus(titled titles: Set<String>) {
        guard let mainMenu = NSApp.mainMenu else {
            return
        }

        for title in titles {
            if let menuItem = mainMenu.items.first(where: { $0.title == title }) {
                mainMenu.removeItem(menuItem)
            }
        }
    }

    private func removeUnsupportedTopLevelMenus() {
        DispatchQueue.main.async {
            self.removeMenus(titled: ["File", "Edit", "Format"])
        }
    }

    private func installTextEditingShortcutMonitor() {
        guard keyDownMonitor == nil else {
            return
        }

        keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let action = TextEditingKeyboardCommand.action(
                charactersIgnoringModifiers: event.charactersIgnoringModifiers,
                modifierFlags: event.modifierFlags
            ) else {
                return event
            }

            if NSApp.sendAction(action.selector, to: nil, from: nil) {
                return nil
            }

            return event
        }
    }
}
