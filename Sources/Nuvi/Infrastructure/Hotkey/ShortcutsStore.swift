import Foundation
import Combine

/// Persisted, user-editable shortcuts. Rejected edits never reach UserDefaults.
@MainActor
public final class ShortcutsStore: ObservableObject {
    public static let shared = ShortcutsStore()

    public enum Action: CaseIterable { case toggle, cycleMode, pushToTalk }
    public enum Issue: Equatable { case conflict, unsupported, savedShortcutIgnored, registrationFailed }
    @Published public private(set) var issue: Issue?
    /// Changes only after accepted edits, not when reporting registration errors.
    let changes = PassthroughSubject<Void, Never>()
    private var registrationIssue: Issue?
    /// Actions whose saved shortcut is not used, until another one is chosen.
    private var ignored: Set<Action> = []
    private var standingIssue: Issue? { registrationIssue ?? (ignored.isEmpty ? nil : .savedShortcutIgnored) }
    private let defaults: UserDefaults
    private var storedToggle: KeyCombo
    private var storedCycle: KeyCombo
    private var storedPTT: KeyCombo?

    public var toggle: KeyCombo {
        get { storedToggle }
        set { update(.toggle, to: newValue) }
    }
    public var cycleMode: KeyCombo {
        get { storedCycle }
        set { update(.cycleMode, to: newValue) }
    }
    public var pushToTalk: KeyCombo? {
        get { storedPTT }
        set { update(.pushToTalk, to: newValue) }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var saved: [Action: KeyCombo] = [:]
        for action in Action.allCases {
            guard let data = defaults.data(forKey: Self.key(for: action)),
                let combo = try? JSONDecoder().decode(KeyCombo.self, from: data)
            else { continue }
            if combo.canBeRegistered { saved[action] = combo } else { ignored.insert(action) }
        }
        storedToggle = saved[.toggle] ?? .toggleDefault
        storedCycle = saved[.cycleMode] ?? .cycleDefault
        storedPTT = saved[.pushToTalk]
        guard !ignored.isEmpty else { return }
        issue = .savedShortcutIgnored
        NuviLog.write("Nuvi/hotkey: ignored \(ignored.count) saved shortcuts that would take a typing key")
    }

    private static func key(for action: Action) -> String {
        switch action {
        case .toggle: return "nuvi.sc.toggle"
        case .cycleMode: return "nuvi.sc.cycle"
        case .pushToTalk: return "nuvi.sc.ptt"
        }
    }

    func combo(for action: Action) -> KeyCombo? {
        switch action {
        case .toggle: return toggle
        case .cycleMode: return cycleMode
        case .pushToTalk: return pushToTalk
        }
    }

    /// Compare what the native backend registers, never the display label.
    static func conflicts(_ lhs: KeyCombo, _ rhs: KeyCombo) -> Bool {
        guard lhs.keyCode == rhs.keyCode else { return false }
        return lhs.isModifierOnly
            ? lhs.cocoaModifiers == rhs.cocoaModifiers
            : lhs.carbonModifiers == rhs.carbonModifiers
    }

    @discardableResult
    public func update(_ action: Action, to combo: KeyCombo?) -> Bool {
        guard combo != nil || action == .pushToTalk else { return false }
        let cancelShortcut = KeyCombo(keyCode: 53, cocoaModifiers: [], keyLabel: "esc")
        if let combo,
            Self.conflicts(combo, cancelShortcut)
                || Action.allCases.contains(where: {
                    $0 != action && self.combo(for: $0).map { Self.conflicts(combo, $0) } == true
                })
        {
            issue = .conflict
            return false
        }
        guard combo?.canBeRegistered != false else {
            issue = .unsupported
            return false
        }
        // Choosing the default in place of an ignored one replaces what is saved.
        let replacesIgnored = ignored.remove(action) != nil
        guard replacesIgnored || self.combo(for: action) != combo else { issue = standingIssue; return true }
        objectWillChange.send()
        let key = Self.key(for: action)
        switch action {
        case .toggle: storedToggle = combo!
        case .cycleMode: storedCycle = combo!
        case .pushToTalk: storedPTT = combo
        }
        if let combo, let data = try? JSONEncoder().encode(combo) {
            defaults.set(data, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
        issue = standingIssue
        changes.send()
        return true
    }

    func reportRegistrationIssue(_ issue: Issue?) {
        registrationIssue = issue
        self.issue = standingIssue
    }
}
