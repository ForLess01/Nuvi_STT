import Foundation

/// What a transcription adapter emits while a session runs.
public enum TranscriptionEvent: Sendable {
    /// Live, in-progress text. Replaces the previous partial.
    case partial(String)
    /// Settled text. `TranscriptionResultScope` defines how much it covers.
    case final(String)
}

/// How much of the dictation each result of an adapter covers. Consumers must
/// not infer this from the text: words repeated across two segments look exactly
/// like an engine re-sending text it already settled.
public enum TranscriptionResultScope: Sendable {
    /// Results cover consecutive, non-overlapping stretches of audio. A partial
    /// revises only the segment in progress; each final is appended.
    case segment
    /// Results describe the whole session. Partials may come from a rolling
    /// window, and the final replaces everything reported before it.
    case session
}

/// Failures any adapter may surface through the port.
public enum TranscriptionError: Error, Sendable {
    case unsupportedLocale(String)
    case assetUnavailable
    case engineUnavailable(String)
    case underlying(String)
}
