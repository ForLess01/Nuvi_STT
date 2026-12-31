import Foundation

/// Available dictation locales per engine, plus Whisper auto-detection mapping.
public enum TranscriptionLocaleCatalog {
    public static let autoDetectIdentifier = "auto"

    public static let standardLocales: [String] = [
        "es-ES", "es-419", "en-US", "en-GB", "pt-BR", "fr-FR", "de-DE", "it-IT"
    ]

    /// Broad multilingual set supported by WhisperKit, starting with automatic
    /// language detection followed by the standard locales and major global languages.
    public static let whisperLocales: [String] =
        [autoDetectIdentifier]
        + standardLocales
        + [
            "pt-PT", "ca-ES", "gl-ES", "eu-ES",
            "nl-NL", "sv-SE", "nb-NO", "da-DK", "fi-FI",
            "pl-PL", "cs-CZ", "sk-SK", "hu-HU", "ro-RO",
            "ru-RU", "uk-UA", "el-GR", "tr-TR",
            "ar-SA", "he-IL", "hi-IN",
            "zh-Hans", "zh-Hant", "ja-JP", "ko-KR",
            "vi-VN", "th-TH", "id-ID"
        ]

    public static func locales(for engine: EnginePreference) -> [String] {
        engine == .whisperKit ? whisperLocales : standardLocales
    }

    /// Maps a stored locale identifier to the language code expected by
    /// WhisperKit's `DecodingOptions(language:)`. Returns `nil` for auto-detect.
    public static func whisperLanguageCode(for localeIdentifier: String) -> String? {
        let trimmed = localeIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.caseInsensitiveCompare(autoDetectIdentifier) != .orderedSame else {
            return nil
        }
        return Locale(identifier: trimmed).language.languageCode?.identifier ?? trimmed
    }

    /// Resolves a concrete locale for engines that do not accept `"auto"`.
    public static func concreteLocale(for localeIdentifier: String) -> Locale {
        if localeIdentifier.caseInsensitiveCompare(autoDetectIdentifier) == .orderedSame {
            return Locale(identifier: "es-ES")
        }
        return Locale(identifier: localeIdentifier)
    }

    static func displayName(for code: String, in language: AppLanguage) -> String {
        let spanish = language == .spanish
        switch code {
        case autoDetectIdentifier:
            return spanish ? "Detectar automáticamente (99 idiomas)" : "Auto-detect (99 languages)"
        case "es-ES": return spanish ? "Español (España)" : "Spanish (Spain)"
        case "es-419": return spanish ? "Español (Latinoamérica)" : "Spanish (Latin America)"
        case "en-US": return spanish ? "Inglés (EE. UU.)" : "English (US)"
        case "en-GB": return spanish ? "Inglés (RU)" : "English (UK)"
        case "pt-BR": return spanish ? "Portugués (Brasil)" : "Portuguese (Brazil)"
        case "fr-FR": return spanish ? "Francés" : "French"
        case "de-DE": return spanish ? "Alemán" : "German"
        case "it-IT": return spanish ? "Italiano" : "Italian"
        default:
            let uiLocale = Locale(identifier: spanish ? "es" : "en")
            if let localized = uiLocale.localizedString(forIdentifier: code), !localized.isEmpty {
                return localized.prefix(1).uppercased() + localized.dropFirst()
            }
            return code
        }
    }
}
