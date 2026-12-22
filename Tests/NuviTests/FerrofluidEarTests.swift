import AVFoundation
import simd
import XCTest
@testable import Nuvi

final class FerrofluidEarTests: XCTestCase {
    private let vowel = SIMD8<Float>(0.3, 0.9, 0.7, 0.4, 0.2, 0.1, 0.05, 0.02)

    /// A whisper and a shout move the liquid alike, and neither gets stuck at the top.
    func testEveryLoudnessUsesTheFullRange() {
        for volume in [Float(0.02), 0.1, 0.6] {
            var ear = FerrofluidEar()
            var levels: [Float] = []
            for frame in 0..<180 {
                let syllable = pow(max(0, sin(Float(frame) / 60 * 13)), 2)
                levels.append(hear(&ear, vowel * volume * syllable).level)
            }
            let settled = levels.suffix(120)
            XCTAssertGreaterThan(settled.max() ?? 0, 0.85, "volume \(volume)")
            XCTAssertLessThan(settled.min() ?? 1, 0.1, "volume \(volume)")
        }
    }

    func testRoomNoiseAndSilenceLeaveTheLiquidAlone() {
        var ear = FerrofluidEar()
        for _ in 0..<120 {
            let noise = hear(&ear, SIMD8(repeating: 0.0008))
            XCTAssertLessThan(noise.level, 0.1)
            XCTAssertLessThan(noise.bands.max(), 0.1)
        }
        XCTAssertEqual(hear(&ear, .zero), .zero)
    }

    /// In music that never goes quiet, a drum still has to show.
    func testAChangeStandsOutFromASteadySound() {
        var ear = FerrofluidEar()
        var steady = AudioSpectrum.zero
        for _ in 0..<240 { steady = hear(&ear, vowel * 0.1) }
        let drum = hear(&ear, vowel * 0.1 + SIMD8(0.12, 0, 0, 0, 0, 0, 0, 0))
        XCTAssertGreaterThan(drum.bands[0], steady.bands[0] + 0.2)
    }

    func testBandsSeparatePitchesWithoutClipping() {
        let rate: Float = 48_000
        func bands(_ frequency: Float, _ amplitude: Float) -> SIMD8<Float> {
            let samples = (0..<1024).map { amplitude * sin(2 * .pi * frequency * Float($0) / rate) }
            return AudioSpectrumAnalyzer(fftSize: 1024).analyze(samples: samples, sampleRate: rate).bands
        }
        var previous = -1
        for frequency in [Float(110), 600, 1800, 6000] {
            let sound = bands(frequency, 0.5)
            let loudest = (0..<8).max { sound[$0] < sound[$1] } ?? 0
            XCTAssertGreaterThan(loudest, previous)
            XCTAssertEqual((sound * sound).sum().squareRoot(), 0.354, accuracy: 0.03)
            previous = loudest
        }
        XCTAssertEqual(bands(600, 1).max() / bands(600, 0.5).max(), 2, accuracy: 0.01)
    }

    /// A click between two measurements used to be thrown away.
    func testNoCapturedSampleIsIgnored() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        func buffer(_ value: Float) throws -> AVAudioPCMBuffer {
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 256))
            buffer.frameLength = 256
            for frame in 0..<256 { buffer.floatChannelData![0][frame] = frame.isMultiple(of: 2) ? value : -value }
            return buffer
        }
        let analyzer = AudioSpectrumAnalyzer(fftSize: 1024)
        analyzer.ingest(buffer: try buffer(0.05))
        analyzer.ingest(buffer: try buffer(0))
        XCTAssertGreaterThan(analyzer.measure(sampleRate: 48_000).level, 0.3)
    }

    private func hear(_ ear: inout FerrofluidEar, _ bands: SIMD8<Float>) -> AudioSpectrum {
        ear.hear(AudioSpectrum(level: 0, bass: 0, mid: 0, treble: 0, bands: bands), sensitivity: 1, dt: 1.0 / 60)
    }
}
