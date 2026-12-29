import AppKit
import CoreAudio

/// An app whose sound can be transcribed.
struct AudioApp: Identifiable, Equatable {
    let bundleID: String
    let name: String
    var id: String { bundleID }

    init(bundleID: String, name: String) {
        self.bundleID = bundleID
        // Some apps, such as WhatsApp, start their name with an invisible mark.
        self.name = name.trimmingCharacters(in: .controlCharacters.union(.whitespaces))
    }

    /// Open apps with a window of their own that have used audio.
    static func running() -> [AudioApp] {
        listed(
            processes().compactMap { process in
                guard let app = owner(of: process), app.activationPolicy == .regular,
                    let bundleID = app.bundleIdentifier, bundleID != Bundle.main.bundleIdentifier
                else { return nil }
                return AudioApp(bundleID: bundleID, name: app.localizedName ?? bundleID)
            })
    }

    /// One entry per app, however many processes play for it.
    static func listed(_ apps: [AudioApp]) -> [AudioApp] {
        var seen: Set<String> = []
        return apps.filter { seen.insert($0.bundleID).inserted }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func processes(of bundleID: String) -> Set<AudioObjectID> {
        Set(processes().filter { owner(of: $0)?.bundleIdentifier == bundleID })
    }

    static func name(of bundleID: String) -> String {
        if let name = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.localizedName {
            return AudioApp(bundleID: bundleID, name: name).name
        }
        return url(of: bundleID)?.deletingPathExtension().lastPathComponent ?? bundleID
    }

    static func icon(of bundleID: String, size: CGFloat = 16) -> NSImage? {
        guard let url = url(of: bundleID),
            let icon = NSWorkspace.shared.icon(forFile: url.path).copy() as? NSImage
        else { return nil }
        icon.size = NSSize(width: size, height: size)
        return icon
    }

    private static func url(of bundleID: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }

    private static func processes() -> [AudioObjectID] {
        var address = address(kAudioHardwarePropertyProcessObjectList)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    /// Browsers and many other apps play from a helper process, so the sound is matched
    /// to the app macOS holds responsible for it, as its own privacy prompts do.
    private static func owner(of process: AudioObjectID) -> NSRunningApplication? {
        var address = address(kAudioProcessPropertyPID)
        var pid: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        guard AudioObjectGetPropertyData(process, &address, 0, nil, &size, &pid) == noErr, pid > 0 else { return nil }
        if let responsible = responsiblePID?(pid), responsible > 0,
            let app = NSRunningApplication(processIdentifier: responsible)
        {
            return app
        }
        return NSRunningApplication(processIdentifier: pid)
    }

    /// There is no public equivalent. Without it only the apps that play from their main
    /// process are listed.
    private static let responsiblePID: (@convention(c) (pid_t) -> pid_t)? = {
        let anyImage = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        return dlsym(anyImage, "responsibility_get_pid_responsible_for_pid").map {
            unsafeBitCast($0, to: (@convention(c) (pid_t) -> pid_t).self)
        }
    }()

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
        )
    }
}
