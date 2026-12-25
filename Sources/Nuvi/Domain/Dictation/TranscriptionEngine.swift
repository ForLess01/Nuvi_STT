import Foundation
import AVFoundation

/// The PORT. The whole application talks to transcription exclusively through
/// this protocol — it never references SpeechAnalyzer or WhisperKit directly.
///
/// That is what makes the "hybrid" strategy clean instead of a tangle: each
/// engine is an adapter behind this single contract, and swapping or routing
/// between them is a decision made in one factory, not scattered across the UI.
public protocol TranscriptionEngine: AnyObject, Sendable {
    /// Stable identifier for diagnostics / settings (e.g. "speech-analyzer").
    var identifier: String { get }

    /// What each emitted result covers. Read it after `prepare`, because a
    /// routing adapter may only know its active engine by then. Deliberately
    /// has no default: a wrong guess silently drops or duplicates words.
    var resultScope: TranscriptionResultScope { get }

    /// The most audio one dictation can hold in seconds, or nil when there is no limit.
    var longestDictation: TimeInterval? { get }

    /// Prepare for a locale and engine configuration: download/allocate models
    /// if the adapter needs to. Called once before the first session for that
    /// configuration and locale pair.
    func prepare(locale: Locale) async throws

    /// Consume a stream of microphone buffers and emit transcription events.
    /// The returned stream finishes after the final event once `audio` ends.
    func transcribe(
        _ audio: AsyncStream<AVAudioPCMBuffer>
    ) -> AsyncThrowingStream<TranscriptionEvent, Error>

    /// Consume microphone buffers while optionally favoring an incremental
    /// recognition path for text that is inserted while it is spoken. Without it an
    /// engine may still emit partials for display. Engines that are already streaming can keep their
    /// normal implementation; batch engines may opt into a live adapter.
    func transcribe(
        _ audio: AsyncStream<AVAudioPCMBuffer>,
        reportingPartials: Bool
    ) -> AsyncThrowingStream<TranscriptionEvent, Error>
}

public extension TranscriptionEngine {
    var longestDictation: TimeInterval? { nil }

    func transcribe(
        _ audio: AsyncStream<AVAudioPCMBuffer>,
        reportingPartials: Bool
    ) -> AsyncThrowingStream<TranscriptionEvent, Error> {
        transcribe(audio)
    }
}
