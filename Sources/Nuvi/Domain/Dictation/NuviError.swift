import Foundation

/// Single catalog of user-facing failures, each with a stable code.
///
/// The point is to make every failure traceable: no more silent dead-ends. A code
/// shows in the pill ("…(NUVI-T03)") and is logged as `Nuvi/error [NUVI-T03]: …`,
/// so a user can report exactly what failed and we can grep for it. Codes are never reused:
/// A04 and T04 were retired.
///
/// Code ranges:
///   A = Audio capture     T = Transcription     O = Output / injection     X = Unexpected
public struct NuviError: Error, Sendable, Equatable {
    public let code: String
    public let message: String
    /// The technical reason. It goes to the log and never to the pill, where it does not fit.
    public let detail: String?

    public init(_ code: String, _ message: String, detail: String? = nil) {
        self.code = code
        self.message = message
        self.detail = detail
    }

    /// One line for the log.
    var logText: String { "[\(code)]: \(message)" + (detail.map { " — \($0)" } ?? "") }

    /// One-liner for the pill: human message with the code appended for support.
    public var display: String { "\(message) (\(code))" }
}

/// Why a finished dictation did not reach the focused field.
public enum InsertionFailure: Sendable, Equatable {
    /// The field could not be recognized. The text is on the clipboard.
    case fieldNotRecognized
    /// The keyboard or paste events could not be sent.
    case eventsNotSent
    /// The user moved to another field before the text was complete.
    case targetChanged
    /// The app took the text but its field never showed it.
    case notConfirmed
    /// Without Accessibility nothing can be checked or pasted.
    case accessibilityMissing
}

public extension NuviError {
    // MARK: Audio (A)
    static var micPermissionDenied: NuviError {
        NuviError("NUVI-A01", trLocalized("Microphone access denied", "Sin permiso para usar el micrófono"))
    }
    static var micInUse: NuviError {
        NuviError("NUVI-A02", trLocalized("Another app is using the microphone", "Otra app está usando el micrófono"))
    }
    static func micUnavailable(_ reason: String) -> NuviError {
        NuviError(
            "NUVI-A03",
            trLocalized(
                "The selected audio input is not available", "La entrada de audio elegida no está disponible"
            ), detail: reason)
    }
    static var noAudioReceived: NuviError {
        NuviError("NUVI-A05", trLocalized("No sound arrived from the microphone", "No llegó sonido del micrófono"))
    }
    static func nativeDuckingUnavailable(_ reason: String) -> NuviError {
        NuviError(
            "NUVI-A06",
            trLocalized(
                "Audio Ducking does not work with this input", "Audio Ducking no funciona con esta entrada"
            ), detail: reason)
    }

    /// macOS does not say whether the permission is missing or nothing is playing.
    static var systemAudioSilent: NuviError {
        NuviError(
            "NUVI-A07",
            trLocalized(
                "No sound arrived: check playback and permission",
                "No llegó sonido: revisa la reproducción y el permiso"
            ))
    }

    static var captureInterrupted: NuviError {
        NuviError(
            "NUVI-A08",
            trLocalized(
                "The audio input was lost: check the end", "Se perdió la entrada de audio: revisa el final"
            ))
    }

    // MARK: Transcription (T)
    static func unsupportedLocale(_ id: String) -> NuviError {
        NuviError("NUVI-T01", trLocalized("Language not supported: \(id)", "Idioma no compatible: \(id)"))
    }
    static func engineUnavailable(_ reason: String) -> NuviError {
        NuviError(
            "NUVI-T02",
            trLocalized(
                "The speech engine is not available", "El motor de voz no está disponible"
            ), detail: reason)
    }
    static var assetUnavailable: NuviError {
        NuviError("NUVI-T03", trLocalized("The speech model is not installed", "El modelo de voz no está instalado"))
    }
    static var noSpeechDetected: NuviError {
        NuviError("NUVI-T05", trLocalized("No speech detected", "No se detectó voz"))
    }
    static var speechPermissionDenied: NuviError {
        NuviError(
            "NUVI-T08",
            trLocalized(
                "Allow Speech Recognition for Nuvi", "Permite Reconocimiento de voz a Nuvi"
            ))
    }
    static func engineFailed(_ reason: String) -> NuviError {
        NuviError(
            "NUVI-T06",
            trLocalized(
                "The speech model failed: try again", "El modelo de voz falló: prueba de nuevo"
            ), detail: reason)
    }
    static func modelNotLoaded(_ reason: String) -> NuviError {
        NuviError(
            "NUVI-T09",
            trLocalized(
                "The speech model did not load: download it again", "El modelo de voz no cargó: descárgalo de nuevo"
            ), detail: reason)
    }
    static func translationFailed(_ reason: String) -> NuviError {
        NuviError(
            "NUVI-T07",
            trLocalized(
                "The text could not be translated", "No se pudo traducir el texto"
            ), detail: reason)
    }

    // MARK: Output (O)
    static func insertion(_ failure: InsertionFailure) -> NuviError {
        switch failure {
        case .fieldNotRecognized:
            return NuviError(
                "NUVI-O01",
                trLocalized(
                    "Field not recognized. Text copied: press ⌘V", "Campo no reconocido. Texto copiado: pulsa ⌘V"
                ))
        case .eventsNotSent:
            return NuviError("NUVI-O02", trLocalized("The text could not be inserted", "No se pudo insertar el texto"))
        case .targetChanged:
            return NuviError(
                "NUVI-O04",
                trLocalized(
                    "The text field changed while inserting", "El campo de texto cambió al insertar"
                ))
        case .notConfirmed:
            return NuviError(
                "NUVI-O05",
                trLocalized(
                    "The app did not confirm the text: check it", "La app no confirmó el texto: revísalo"
                ))
        case .accessibilityMissing:
            return NuviError(
                "NUVI-O06",
                trLocalized(
                    "Allow Accessibility for Nuvi to insert text", "Permite Accesibilidad a Nuvi para insertar texto"
                ))
        }
    }
    static func liveTargetUnavailable(_ reason: String) -> NuviError { NuviError("NUVI-O03", reason) }

    // MARK: Unexpected (X)
    static func unexpected(_ reason: String) -> NuviError { NuviError("NUVI-X01", reason) }
}
