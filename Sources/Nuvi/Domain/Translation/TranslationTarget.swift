import Foundation

/// The language Nuvi delivers after transcription. `original` preserves the
/// recognized text; every other case asks Apple's Translation framework to
/// detect the source language and produce the selected regional output.
public enum TranslationTarget: String, CaseIterable, Sendable {
    case original
    case englishUS
    case englishUK
    case portugueseBrazil
    case spanish
    case french
    case german
    case italian

    public var label: String {
        switch self {
        case .original: return "Original"
        case .englishUS: return "English (US)"
        case .englishUK: return "English (UK)"
        case .portugueseBrazil: return "Português (Brasil)"
        case .spanish: return "Español"
        case .french: return "Français"
        case .german: return "Deutsch"
        case .italian: return "Italiano"
        }
    }

    /// Apple's supported-language catalog represents US English and Brazilian
    /// Portuguese as the unqualified defaults, while UK English is regional.
    public var language: Locale.Language? {
        switch self {
        case .original: return nil
        case .englishUS: return Locale.Language(identifier: "en")
        case .englishUK: return Locale.Language(identifier: "en-GB")
        case .portugueseBrazil: return Locale.Language(identifier: "pt")
        case .spanish: return Locale.Language(identifier: "es")
        case .french: return Locale.Language(identifier: "fr")
        case .german: return Locale.Language(identifier: "de")
        case .italian: return Locale.Language(identifier: "it")
        }
    }
}
