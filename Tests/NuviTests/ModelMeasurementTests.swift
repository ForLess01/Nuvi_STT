import AVFoundation
import XCTest
@testable import Nuvi

/// Gives the figures of `ModelsCatalog.json`. See "Measuring the models" in docs/development.md.
final class ModelMeasurementTests: XCTestCase {
    func testMeasureModel() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let id = environment["NUVI_MEASURE_MODEL"], let folder = environment["NUVI_MEASURE_AUDIO"] else {
            throw XCTSkip("Measurement only")
        }
        var line = "MEASURE \(id)"
        for (language, name) in [("es", "es_419"), ("en", "en_us")] {
            let audio = URL(fileURLWithPath: folder).appendingPathComponent(name)
            let engine: any TranscriptionEngine =
                id.hasPrefix("parakeet-")
                ? ParakeetEngine(modelId: id) : WhisperKitEngine(modelName: id)
            let locale = Locale(identifier: name)
            try await engine.prepare(locale: locale)

            var wrong = 0, said = 0, seconds = 0.0, waited = 0.0
            for (index, row) in try Self.clips(in: audio).enumerated() {
                let file = try AVAudioFile(forReading: audio.appendingPathComponent(row.name + ".wav"))
                // The first clip also warms the model up.
                if index == 0 { _ = try await Self.transcribe(file, with: engine); file.framePosition = 0 }
                let start = Date()
                let heard = try await Self.transcribe(file, with: engine)
                waited += Date().timeIntervalSince(start)
                seconds += Double(file.length) / file.processingFormat.sampleRate
                let expected = Self.words(row.text, locale: locale)
                let errors = Self.distance(expected, Self.words(heard, locale: locale))
                wrong += errors
                said += expected.count
                if environment["NUVI_MEASURE_DETAIL"] != nil { print("CLIP \(id) \(row.name) \(errors)/\(expected.count) \(heard)") }
            }
            line += String(format: " %@: %.2f wrong per 100 words, %.0fx", language, 100 * Double(wrong) / Double(said), seconds / waited)
        }
        print(line + ", " + Self.memory())
    }

    func testMeasurementCountsWordsAndNotSpelling() {
        let spanish = Locale(identifier: "es_419")
        XCTAssertEqual(Self.words("¡Hola, Ñandú! Son 25.", locale: spanish), ["hola", "ñandú", "son", "veinticinco"])
        XCTAssertEqual(Self.distance(["a", "b", "c"], ["a", "x", "c", "d"]), 2)
        XCTAssertEqual(Self.distance([], ["a"]), 1)
    }

    private static func clips(in folder: URL) throws -> [(name: String, text: String)] {
        let transcript = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .first { $0.pathExtension == "txt" })
        return try String(contentsOf: transcript, encoding: .utf8).split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            let audio = folder.appendingPathComponent((parts.first ?? "") + ".wav")
            return parts.count == 2 && FileManager.default.fileExists(atPath: audio.path) ? (parts[0], parts[1]) : nil
        }
    }

    private static func transcribe(_ file: AVAudioFile, with engine: any TranscriptionEngine) async throws -> String {
        let (audio, continuation) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        var buffers: [AVAudioPCMBuffer] = []
        while file.framePosition < file.length {
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4_096))
            try file.read(into: buffer)
            buffers.append(buffer)
        }
        // The recordings are up to 40 dB quieter than somebody dictating.
        let samples = buffers.map { UnsafeMutableBufferPointer(start: $0.floatChannelData![0], count: Int($0.frameLength)) }
        let level = (samples.joined().reduce(0) { $0 + $1 * $1 } / Float(file.length)).squareRoot()
        let peak = samples.joined().reduce(0) { max($0, abs($1)) }
        let gain = min(0.07 / level, 0.99 / peak)
        for buffer in samples { for index in buffer.indices { buffer[index] *= gain } }
        for buffer in buffers {
            nonisolated(unsafe) let buffer = buffer
            continuation.yield(buffer)
        }
        continuation.finish()
        var text = ""
        for try await event in engine.transcribe(audio, reportingPartials: false) {
            if case .final(let final) = event { text = final }
        }
        return text
    }

    /// Case, punctuation and "25" or "twenty-five" are not errors; accents are.
    private static func words(_ text: String, locale: Locale) -> [String] {
        let speller = NumberFormatter()
        speller.locale = locale
        speller.numberStyle = .spellOut
        return text.lowercased().split { !$0.isLetter && !$0.isNumber }.flatMap { word -> [String] in
            guard let number = Int(word), let spelled = speller.string(from: number as NSNumber) else { return [String(word)] }
            return spelled.lowercased().split { !$0.isLetter }.map(String.init)
        }
    }

    private static func distance(_ a: [String], _ b: [String]) -> Int {
        var row = Array(0...b.count)
        for (i, x) in a.enumerated() {
            var diagonal = row[0]
            row[0] = i + 1
            for (j, y) in b.enumerated() {
                let above = row[j + 1]
                row[j + 1] = min(diagonal + (x == y ? 0 : 1), above + 1, row[j] + 1)
                diagonal = above
            }
        }
        return row[b.count]
    }

    private static func memory() -> String {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        func megabytes(_ bytes: Int64) -> String { "\(bytes / 1_000_000) MB" }
        return "app \(megabytes(Int64(info.phys_footprint))), peak \(megabytes(info.ledger_phys_footprint_peak)), "
            + "neural \(megabytes(info.ledger_tag_neural_nofootprint)) + \(megabytes(info.ledger_tag_neural_footprint))"
    }
}
