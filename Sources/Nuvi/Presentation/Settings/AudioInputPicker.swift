import SwiftUI

/// Every audio input by the name macOS gives it, plus the output whose sound can be
/// transcribed. Used in Settings and in the menu.
struct AudioInputPicker: View {
    @Binding var selection: AudioInputSelection
    let copy: StatusMenuCopy
    @StateObject private var monitor = AudioInputDeviceMonitor()

    var body: some View {
        Picker(copy.listenTo, selection: $selection) {
            Text(copy.automaticInput(monitor.automaticName)).tag(AudioInputSelection.automatic)
            Text(copy.defaultInput(monitor.defaultInputName)).tag(AudioInputSelection.systemDefault)
            devices(copy.inputDevices, monitor.devices.filter { !$0.isVirtual })
            devices(copy.virtualDevices, monitor.devices.filter(\.isVirtual))
            Section(copy.systemSound) {
                Text(copy.soundFrom(monitor.outputName)).tag(AudioInputSelection.systemAudio)
            }
            if case let .device(uid) = selection, !monitor.devices.contains(where: { $0.uid == uid }) {
                Divider()
                Text(copy.disconnectedDevice).tag(selection)
            }
        }
    }

    @ViewBuilder
    private func devices(_ title: String, _ devices: [AudioInputDevice.Device]) -> some View {
        if !devices.isEmpty {
            Section(title) {
                ForEach(devices) { Text($0.name).tag(AudioInputSelection.device(uid: $0.uid)) }
            }
        }
    }
}
