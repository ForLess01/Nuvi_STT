@preconcurrency import AVFoundation
import CoreMedia
import Foundation

/// Transcribes local audio and video files (`.m4a`, `.mp3`, `.wav`, `.mp4`,
/// `.mov`, etc.) using any Nuvi `TranscriptionEngine`, streaming 16 kHz mono
/// Float32 PCM via `AVAssetReader` so long recordings stay bounded in memory.
enum AudioFileTranscriptionService {
    struct Result: Equatable, Sendable {
        let text: String
        let durationSeconds: Double
    }

    enum FileError: LocalizedError, Equatable {
        case noAudioTrack
        case readerSetupFailed(String)
        case emptyTranscript

        var errorDescription: String? {
            switch self {
            case .noAudioTrack:
                return "No audio track was found in this file."
            case .readerSetupFailed(let reason):
                return "Could not read audio from file: \(reason)"
            case .emptyTranscript:
                return "No speech was detected in this file."
            }
        }
    }

    static func transcribe(
        fileURL: URL,
        engine: TranscriptionEngine,
        locale: Locale,
        onProgress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> Result {
        try await engine.prepare(locale: locale)
        try Task.checkCancellation()

        let asset = AVURLAsset(url: fileURL)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = audioTracks.first else {
            throw FileError.noAudioTrack
        }
        let duration = try await asset.load(.duration)
        let durationSeconds = max(0, CMTimeGetSeconds(duration).isFinite ? CMTimeGetSeconds(duration) : 0)

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw FileError.readerSetupFailed(error.localizedDescription)
        }

        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw FileError.readerSetupFailed("Unsupported audio format")
        }
        reader.add(output)
        guard reader.startReading() else {
            throw FileError.readerSetupFailed(reader.error?.localizedDescription ?? "Reader failed to start")
        }

        guard
            let pcmFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: 16_000,
                channels: 1,
                interleaved: false
            )
        else {
            throw FileError.readerSetupFailed("Could not create PCM format")
        }

        let (stream, continuation) = AsyncStream<AVAudioPCMBuffer>.makeStream(bufferingPolicy: .bufferingOldest(64))

        let readerTask = Task.detached(priority: .userInitiated) {
            defer {
                if reader.status == .reading { reader.cancelReading() }
                continuation.finish()
            }
            var totalSamplesRead = 0
            while reader.status == .reading {
                if Task.isCancelled { return }
                guard let sampleBuffer = output.copyNextSampleBuffer() else { break }
                if let buffer = Self.makePCMBuffer(from: sampleBuffer, format: pcmFormat) {
                    totalSamplesRead += Int(buffer.frameLength)
                    continuation.yield(buffer)
                    if durationSeconds > 0 {
                        let progress = min(0.95, Double(totalSamplesRead) / (16_000.0 * durationSeconds))
                        onProgress(progress)
                    }
                }
                CMSampleBufferInvalidate(sampleBuffer)
            }
        }

        var assembled = ""
        var segmentPieces: [String] = []
        do {
            for try await event in engine.transcribe(stream, reportingPartials: false) {
                try Task.checkCancellation()
                if case .final(let chunk) = event {
                    let clean = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !clean.isEmpty else { continue }
                    if engine.resultScope == .segment {
                        segmentPieces.append(clean)
                    } else {
                        assembled = clean
                    }
                }
            }
        } catch {
            readerTask.cancel()
            await readerTask.value
            throw error
        }

        await readerTask.value
        onProgress(1.0)

        let finalText =
            engine.resultScope == .segment
            ? segmentPieces.joined(separator: " ")
            : assembled
        let trimmed = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw FileError.emptyTranscript }
        return Result(text: trimmed, durationSeconds: durationSeconds)
    }

    private static func makePCMBuffer(
        from sampleBuffer: CMSampleBuffer,
        format: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        let frameCount = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frameCount > 0,
            let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer),
            let pcmBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount)),
            let destination = pcmBuffer.floatChannelData?[0]
        else { return nil }

        let byteCount = frameCount * MemoryLayout<Float>.size
        let status = CMBlockBufferCopyDataBytes(
            blockBuffer,
            atOffset: 0,
            dataLength: byteCount,
            destination: destination
        )
        guard status == kCMBlockBufferNoErr else { return nil }
        pcmBuffer.frameLength = AVAudioFrameCount(frameCount)
        return pcmBuffer
    }
}

/// Formats a transcript into standard SubRip (`.srt`) subtitle cues.
enum SRTFormatter {
    static func format(text: String, durationSeconds: Double, maxWordsPerCue: Int = 12) -> String {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return "" }

        var cues: [String] = []
        var current: [String] = []
        for word in words {
            current.append(word)
            let endsSentence = word.last.map { ".?!…".contains($0) } ?? false
            if current.count >= maxWordsPerCue || (endsSentence && current.count >= 4) {
                cues.append(current.joined(separator: " "))
                current.removeAll(keepingCapacity: true)
            }
        }
        if !current.isEmpty {
            cues.append(current.joined(separator: " "))
        }

        let totalDuration = max(Double(cues.count), durationSeconds)
        let totalWords = max(1, words.count)
        var elapsed = 0.0
        var blocks: [String] = []
        for (index, cue) in cues.enumerated() {
            let cueWordCount = cue.split(whereSeparator: \.isWhitespace).count
            let share = totalDuration * (Double(cueWordCount) / Double(totalWords))
            let start = elapsed
            let end = index == cues.count - 1 ? totalDuration : min(totalDuration, elapsed + max(0.8, share))
            elapsed = end
            blocks.append(
                """
                \(index + 1)
                \(timestamp(start)) --> \(timestamp(end))
                \(cue)
                """
            )
        }
        return blocks.joined(separator: "\n\n") + "\n"
    }

    static func timestamp(_ seconds: Double) -> String {
        let clamped = max(0, seconds)
        let totalMillis = Int((clamped * 1000).rounded())
        let hours = totalMillis / 3_600_000
        let minutes = (totalMillis % 3_600_000) / 60_000
        let secs = (totalMillis % 60_000) / 1000
        let millis = totalMillis % 1000
        return String(format: "%02d:%02d:%02d,%03d", hours, minutes, secs, millis)
    }
}
