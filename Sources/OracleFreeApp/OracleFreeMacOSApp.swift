import AppKit
import SwiftUI
import OracleFreeKit

@main
struct OracleFreeMacOSApp: App {
    @NSApplicationDelegateAdaptor(OracleFreeApplicationDelegate.self) private var appDelegate
    @State private var appViewModel = AppViewModel(runtimeDetector: DefaultContainerRuntimeDetector())
    @State private var runtimeSelectionViewModel = RuntimeSelectionViewModel(availableRuntimes: [])
    @State private var containerSettingsViewModel: OracleContainerSettingsViewModel
    @State private var runtimeSession: RuntimeSessionCoordinator
    @State private var showsConfigurationDialog = false

    init() {
        let containerSettingsViewModel = OracleContainerSettingsViewModel()
        self._containerSettingsViewModel = State(initialValue: containerSettingsViewModel)
        self._runtimeSession = State(initialValue: RuntimeSessionCoordinator(settings: containerSettingsViewModel.settings))
    }

    var body: some Scene {
        WindowGroup(OracleFreeAppMetadata.displayName, id: OracleFreeWindowID.main) {
            RootView(
                appViewModel: appViewModel,
                selectionViewModel: runtimeSession.machineSelection,
                runtimeSelectionViewModel: runtimeSelectionViewModel,
                oracleInstanceViewModel: runtimeSession.instance,
                activationError: runtimeSession.activationError,
                canChangeRuntime: runtimeSession.canChangeRuntime,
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
                        runtimeSession.settings = containerSettingsViewModel.settings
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
            .alert(
                runtimeSession.commandFailureAlert?.title ?? "Runtime command failed",
                isPresented: Binding {
                    runtimeSession.commandFailureAlert != nil
                } set: { isPresented in
                    if !isPresented { runtimeSession.clearCommandFailureAlert() }
                }
            ) {
                Button("OK") { runtimeSession.clearCommandFailureAlert() }
            } message: {
                Text(runtimeSession.commandFailureAlert?.message ?? "")
            }
            .task {
                let session = runtimeSession
                appDelegate.shutdownHandler = { await session.stopBeforeTermination() }
                await appViewModel.loadRuntimes()
                runtimeSelectionViewModel.updateAvailableRuntimes(availableRuntimes)
            }
            .onChange(of: requestedRuntime, initial: true) { _, kind in
                runtimeSession.selectRuntime(
                    kind,
                    executablePaths: kind.map { appViewModel.executablePaths(for: $0) } ?? .empty
                )
            }
            .onChange(of: runtimeSession.machineSelection.status) {
                runtimeSession.updateMachineSession()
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
            OracleFreeMenuBarView(viewModel: runtimeSession.instance) {
                showsConfigurationDialog = true
            }
        } label: {
            OracleFreeMenuBarIcon()
        }
        .menuBarExtraStyle(.menu)
    }

    private var availableRuntimes: [ContainerRuntimeKind] {
        guard case let .runtimeAvailability(availability) = appViewModel.status else { return [] }
        switch availability {
        case let .oneRuntimeAvailable(runtime, _):
            return [runtime]
        case let .multipleRuntimesAvailable(runtimes, _):
            return runtimes
        case .noSupportedRuntimeInstalled:
            return []
        }
    }

    private var requestedRuntime: ContainerRuntimeKind? {
        let available = availableRuntimes
        if available.count == 1 { return available.first }
        guard let selected = runtimeSelectionViewModel.selectedRuntime, available.contains(selected) else { return nil }
        return selected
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
            return .terminateLater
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
