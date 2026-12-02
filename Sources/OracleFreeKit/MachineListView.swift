import SwiftUI

public struct MachineListView: View {
    private let machines: [PodmanMachine]
    private let selectionViewModel: MachineSelectionViewModel

    public init(machines: [PodmanMachine], selectionViewModel: MachineSelectionViewModel) {
        self.machines = machines
        self.selectionViewModel = selectionViewModel
    }

    public var body: some View {
        List(machines) { machine in
            Button {
                selectionViewModel.select(machine)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(machine.name)
                    Text(machine.connectionName)
                }
            }
            .buttonStyle(.plain)
        }
    }
}
