import Foundation
import Combine

/// A custom text replacement or voice snippet. Covers spelling fixes for names
/// and jargon as well as multi-word spoken triggers that expand into URLs,
/// addresses, or multiline templates.
public struct VocabularyRule: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var from: String
    public var to: String
    public var isSnippet: Bool

    public init(id: UUID = UUID(), from: String = "", to: String = "", isSnippet: Bool = false) {
        self.id = id
        self.from = from
        self.to = to
        self.isSnippet = isSnippet
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        from = try values.decode(String.self, forKey: .from)
        to = try values.decode(String.self, forKey: .to)
        isSnippet = try values.decodeIfPresent(Bool.self, forKey: .isSnippet) ?? false
    }
}

/// Observable, persisted vocabulary and voice snippets. `apply` runs the
/// replacements on a final transcript right before injection.
@MainActor
public final class VocabularyStore: ObservableObject {
    public static let shared = VocabularyStore()

    @Published public var rules: [VocabularyRule] {
        didSet {
            recompile()
            save()
        }
    }

    private struct CompiledRule {
        let from: String
        let to: String
        let isSnippet: Bool
        let regex: NSRegularExpression
        let template: String
    }

    private var compiledRules: [CompiledRule] = []
    private let key = "nuvi.vocabulary"
    private let defaults: UserDefaults
    private var pendingSave: DispatchWorkItem?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: key),
            let decoded = try? JSONDecoder().decode([VocabularyRule].self, from: data)
        {
            rules = decoded
        } else {
            rules = []
        }
        recompile()
    }

    public func add(isSnippet: Bool = false) {
        rules.append(VocabularyRule(isSnippet: isSnippet))
    }

    public func delete(_ rule: VocabularyRule) {
        rules.removeAll { $0.id == rule.id }
    }

    private func recompile() {
        // Longer triggers match first so specific snippets beat shorter prefixes.
        let ordered = rules.sorted { $0.from.count > $1.from.count }
        compiledRules = ordered.compactMap { rule in
            let trigger = rule.from.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trigger.isEmpty else { return nil }
            let escaped = NSRegularExpression.escapedPattern(for: trigger)
            let pattern = "(?<![\\p{L}\\p{N}_])\(escaped)(?![\\p{L}\\p{N}_])"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
            let template = NSRegularExpression.escapedTemplate(for: rule.to)
            return CompiledRule(from: trigger, to: rule.to, isSnippet: rule.isSnippet, regex: regex, template: template)
        }
    }

    /// Case-insensitive whole-word replacement and voice-snippet expansion.
    public func apply(to text: String) -> String {
        guard !compiledRules.isEmpty, !text.isEmpty else { return text }

        // Standalone snippet invocation: drop the trailing ASR period so URLs,
        // emails, and signatures expand cleanly without an unwanted ".".
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let bare =
            (trimmed.count > 1 && trimmed.hasSuffix(".") && !trimmed.hasSuffix(".."))
            ? String(trimmed.dropLast())
            : trimmed
        if let standalone = compiledRules.first(where: {
            $0.isSnippet && bare.caseInsensitiveCompare($0.from) == .orderedSame
        }) {
            return standalone.to
        }

        var result = text
        for item in compiledRules {
            guard result.localizedCaseInsensitiveContains(item.from) else { continue }
            let range = NSRange(result.startIndex..., in: result)
            result = item.regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: item.template)
        }
        return result
    }

    /// Edits wait a moment to be saved together. Quitting must not lose the last one.
    func flushPendingSave() {
        pendingSave?.perform()
        pendingSave?.cancel()
        pendingSave = nil
    }

    private func save() {
        pendingSave?.cancel()
        let rules = rules
        let key = key
        let defaults = defaults
        let work = DispatchWorkItem {
            if let data = try? JSONEncoder().encode(rules) {
                defaults.set(data, forKey: key)
            }
        }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }
}
