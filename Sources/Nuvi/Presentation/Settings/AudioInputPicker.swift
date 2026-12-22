import SwiftUI

/// Every audio input by the name macOS gives it, plus the sound of the Mac: all of it or
/// one app. Used in Settings and in the menu.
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
            Section(copy.playingOnThisMac) {
                Text(copy.systemAudio).tag(AudioInputSelection.systemAudio)
                ForEach(apps) { app in
                    Label {
                        Text(app.name)
                    } icon: {
                        if let icon = AudioApp.icon(of: app.bundleID) { Image(nsImage: icon) }
                    }
                    .tag(AudioInputSelection.app(bundleID: app.bundleID))
                }
            }
            if case let .device(uid) = selection, !monitor.devices.contains(where: { $0.uid == uid }) {
                Divider()
                Text(copy.disconnectedDevice).tag(selection)
            }
        }
    }

    /// The chosen app stays in the list while it is closed.
    private var apps: [AudioApp] {
        guard case let .app(bundleID) = selection else { return monitor.apps }
        return AudioApp.listed(monitor.apps + [AudioApp(bundleID: bundleID, name: AudioApp.name(of: bundleID))])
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
