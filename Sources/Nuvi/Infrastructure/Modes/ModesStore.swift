import Foundation
import Combine

/// How a mode reshapes the final transcript.
public enum TextFormatting: String, Codable, CaseIterable, Sendable {
    case none
    case sentenceCase
    case lowercase
    case uppercase

    func label(in language: AppLanguage) -> String {
        let spanish = language == .spanish
        switch self {
        case .none: return spanish ? "Sin cambios" : "As-is"
        case .sentenceCase: return spanish ? "Mayúscula inicial" : "Sentence case"
        case .lowercase: return spanish ? "minúsculas" : "lowercase"
        case .uppercase: return spanish ? "MAYÚSCULAS" : "UPPERCASE"
        }
    }
}

/// A dictation context profile: applies optional vocabulary, filler-word
/// cleanup, a formatting transform, optional on-device AI polishing, and a
/// prefix/suffix. Can auto-activate when a given app is frontmost.
public struct Mode: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var formatting: TextFormatting
    public var prefix: String
    public var suffix: String
    public var useVocabulary: Bool
    public var autoActivateBundleID: String?
    /// Takes the period off the end, as people write in a chat.
    public var dropsFinalPeriod: Bool
    /// Deterministically strips spoken filler words ("um", "uh", "eh", "mmm").
    public var removesFillerWords: Bool
    /// Optional instruction for Apple's on-device FoundationModels rewriter.
    public var aiPrompt: String

    public init(
        id: UUID = UUID(),
        name: String = "New mode",
        formatting: TextFormatting = .none,
        prefix: String = "",
        suffix: String = "",
        useVocabulary: Bool = true,
        autoActivateBundleID: String? = nil,
        dropsFinalPeriod: Bool = false,
        removesFillerWords: Bool = false,
        aiPrompt: String = ""
    ) {
        self.id = id
        self.name = name
        self.formatting = formatting
        self.prefix = prefix
        self.suffix = suffix
        self.useVocabulary = useVocabulary
        self.autoActivateBundleID = autoActivateBundleID
        self.dropsFinalPeriod = dropsFinalPeriod
        self.removesFillerWords = removesFillerWords
        self.aiPrompt = aiPrompt
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        formatting = try values.decode(TextFormatting.self, forKey: .formatting)
        prefix = try values.decode(String.self, forKey: .prefix)
        suffix = try values.decode(String.self, forKey: .suffix)
        useVocabulary = try values.decode(Bool.self, forKey: .useVocabulary)
        autoActivateBundleID = try values.decodeIfPresent(String.self, forKey: .autoActivateBundleID)
        // Versions before 2.5.1 did not save it.
        dropsFinalPeriod = try values.decodeIfPresent(Bool.self, forKey: .dropsFinalPeriod) ?? false
        removesFillerWords = try values.decodeIfPresent(Bool.self, forKey: .removesFillerWords) ?? false
        aiPrompt = try values.decodeIfPresent(String.self, forKey: .aiPrompt) ?? ""
    }

    public static let `default` = Mode(name: "Default")

    /// What Nuvi brings to choose from. The first one leaves the text as it was said.
    static func starters(in language: AppLanguage) -> [Mode] {
        func name(_ en: String, _ es: String) -> String { language == .spanish ? es : en }
        return [
            Mode(name: name("Default", "Predeterminado")),
            Mode(name: name("Message", "Mensaje"), dropsFinalPeriod: true),
            Mode(name: name("Search", "Búsqueda"), formatting: .lowercase, dropsFinalPeriod: true),
            Mode(name: name("List item", "Elemento de lista"), prefix: "- "),
            Mode(name: name("Uppercase", "Mayúsculas"), formatting: .uppercase)
        ]
    }

    /// Optional smart templates offered from the "Add mode" menu.
    static func smartTemplates(in language: AppLanguage) -> [Mode] {
        func text(_ en: String, _ es: String) -> String { language == .spanish ? es : en }
        return [
            Mode(
                name: text("Clean speech", "Habla limpia"),
                removesFillerWords: true
            ),
            Mode(
                name: text("Professional email", "Correo profesional"),
                removesFillerWords: true,
                aiPrompt: text(
                    "Rewrite this dictation as a concise, clear professional email in the same language.",
                    "Reescribe este dictado como un correo profesional claro y conciso en el mismo idioma."
                )
            ),
            Mode(
                name: text("Bullet points", "Puntos clave"),
                removesFillerWords: true,
                aiPrompt: text(
                    "Turn this dictation into concise Markdown bullet points in the same language.",
                    "Convierte este dictado en viñetas concisas en Markdown en el mismo idioma."
                )
            )
        ]
    }

    /// What the mode does to the text, for the menu.
    func summary(in language: AppLanguage) -> String {
        func text(_ en: String, _ es: String) -> String { language == .spanish ? es : en }
        func shown(_ affix: String) -> String {
            let visible = affix.trimmingCharacters(in: .whitespacesAndNewlines)
            if !visible.isEmpty { return "“\(visible)”" }
            return affix.contains(where: \.isNewline) ? text("a new line", "un salto de línea") : text("a space", "un espacio")
        }
        var parts: [String] = []
        if formatting != .none { parts.append(formatting.label(in: language)) }
        if removesFillerWords { parts.append(text("no fillers", "sin muletillas")) }
        if !aiPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append(text("on-device AI", "IA local"))
        }
        if dropsFinalPeriod { parts.append(text("no final period", "sin punto final")) }
        if !prefix.isEmpty { parts.append(text("starts with ", "empieza con ") + shown(prefix)) }
        if !suffix.isEmpty { parts.append(text("ends with ", "termina con ") + shown(suffix)) }
        if !useVocabulary { parts.append(text("no vocabulary", "sin vocabulario")) }
        guard let first = parts.first else { return text("As you say it", "Tal como lo dices") }
        // "lowercase" is written the way it leaves the text.
        parts[0] = formatting == .none ? first.prefix(1).uppercased() + first.dropFirst() : first
        return parts.joined(separator: ", ")
    }

    /// Run the transcript through this mode's deterministic pipeline.
    @MainActor
    public func transform(_ text: String, vocabulary: VocabularyStore) -> String {
        var result = text
        if useVocabulary { result = vocabulary.apply(to: result) }
        if removesFillerWords { result = Self.stripFillerWords(result) }

        switch formatting {
        case .none: break
        case .lowercase: result = result.lowercased()
        case .uppercase: result = result.uppercased()
        case .sentenceCase: result = Self.sentenceCased(result)
        }

        if dropsFinalPeriod, result.count > 1, result.hasSuffix("."), !result.hasSuffix("..") { result.removeLast() }

        return prefix + result + suffix
    }

    /// Removes unambiguous spoken fillers (um, uh, eh, mmm, and comma-delimited
    /// "este," / "o sea," / "you know,") while preserving real words.
    public static func stripFillerWords(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        let startsCapitalized = text.first?.isUppercase == true
        var result = text

        let patterns = [
            // Unambiguous hesitation sounds in Spanish and English.
            #"(?<![\p{L}\p{N}_])(?:u+h+|u+m+|e+h+|e+m+|e+r+m+|h+m+m*|m+m+)(?![\p{L}\p{N}_])(?:[,;]+\s*)?"#,
            // Discourse fillers only when separated by a comma/pause so real phrases stay intact.
            #"(?:^|(?<=[\s,;.!?]))(?:este|o\s+sea|you\s+know),\s+"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                continue
            }
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: "")
        }

        // Normalize leftover spacing and punctuation after removals.
        result = result.replacingOccurrences(of: #"\s+([,.;:!?])"#, with: "$1", options: .regularExpression)
        result = result.replacingOccurrences(of: #"([,.;:!?])\s*,"#, with: "$1", options: .regularExpression)
        result = result.replacingOccurrences(of: #"^[,\s;]+"#, with: "", options: .regularExpression)
        result = result.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
        result = result.trimmingCharacters(in: .whitespacesAndNewlines)

        if startsCapitalized, let first = result.first, first.isLowercase {
            result = first.uppercased() + result.dropFirst()
        }
        return result
    }

    private static func sentenceCased(_ text: String) -> String {
        var output = ""
        var capitalizeNext = true
        for ch in text {
            if capitalizeNext, ch.isLetter {
                output.append(contentsOf: String(ch).uppercased())
                capitalizeNext = false
            } else {
                output.append(ch)
            }
            if ch == "." || ch == "!" || ch == "?" || ch == "\n" {
                capitalizeNext = true
            }
        }
        return output
    }
}

/// Observable, persisted modes plus the active selection.
@MainActor
public final class ModesStore: ObservableObject {
    public static let shared = ModesStore()

    @Published public var modes: [Mode] { didSet { save() } }
    @Published public var activeModeID: UUID { didSet { saveActive() } }

    private let modesKey = "nuvi.modes"
    private let activeKey = "nuvi.activeMode"
    private let defaults: UserDefaults
    private var pendingModesSave: DispatchWorkItem?

    init(defaults: UserDefaults = .standard, language: AppLanguage = LocalizationStore.currentLanguage()) {
        self.defaults = defaults
        var loadedModes: [Mode]
        let saved = defaults.data(forKey: "nuvi.modes")
        var isReadable = saved == nil
        if let saved,
            let decoded = try? JSONDecoder().decode([Mode].self, from: saved),
            !decoded.isEmpty
        {
            loadedModes = decoded
            isReadable = true
        } else {
            loadedModes = [.default]
        }

        // Once, and only to somebody who never made or changed a mode.
        let addsStarters =
            isReadable && !defaults.bool(forKey: "nuvi.modes.starters")
            && loadedModes == [Mode(id: loadedModes[0].id, name: Mode.default.name)]
        if addsStarters {
            var starters = Mode.starters(in: language)
            starters[0].id = loadedModes[0].id
            loadedModes = starters
        }

        let active: UUID
        if let raw = defaults.string(forKey: "nuvi.activeMode"),
            let id = UUID(uuidString: raw),
            loadedModes.contains(where: { $0.id == id })
        {
            active = id
        } else {
            active = loadedModes[0].id
        }

        self.modes = loadedModes
        self.activeModeID = active
        if addsStarters {
            save()
            flushPendingSave()
            saveActive()
        }
        defaults.set(true, forKey: "nuvi.modes.starters")
    }

    public var activeMode: Mode {
        modes.first { $0.id == activeModeID } ?? modes.first ?? .default
    }

    /// Resolve the mode to use: an app-bound mode wins when that app is frontmost,
    /// otherwise the manually-selected active mode.
    public func effectiveMode(frontmostBundleID: String?) -> Mode {
        if let bundleID = frontmostBundleID,
            let bound = modes.first(where: { $0.autoActivateBundleID == bundleID })
        {
            return bound
        }
        return activeMode
    }

    func add(_ mode: Mode = Mode(name: tr("New mode", "Modo nuevo"))) {
        var mode = mode
        mode.id = UUID()
        modes.append(mode)
        activeModeID = mode.id
    }

    public func delete(_ mode: Mode) {
        guard modes.count > 1 else { return } // always keep at least one
        modes.removeAll { $0.id == mode.id }
        if activeModeID == mode.id { activeModeID = modes[0].id }
    }

    /// Cycle to the next mode (used by the change-mode hotkey).
    public func cycle() {
        guard let index = modes.firstIndex(where: { $0.id == activeModeID }) else { return }
        activeModeID = modes[(index + 1) % modes.count].id
    }

    /// Edits wait a moment to be saved together. Quitting must not lose the last one.
    func flushPendingSave() {
        pendingModesSave?.perform()
        pendingModesSave?.cancel()
        pendingModesSave = nil
    }

    private func save() {
        pendingModesSave?.cancel()
        let modes = modes
        let modesKey = modesKey
        let defaults = defaults
        let work = DispatchWorkItem {
            if let data = try? JSONEncoder().encode(modes) {
                defaults.set(data, forKey: modesKey)
            }
        }
        pendingModesSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func saveActive() {
        defaults.set(activeModeID.uuidString, forKey: activeKey)
    }
}
