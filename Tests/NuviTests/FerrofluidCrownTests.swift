import simd
import XCTest
@testable import Nuvi

final class FerrofluidCrownTests: XCTestCase {
    private let voice = AudioSpectrum(level: 0.8, bass: 0.8, mid: 0.7, treble: 0.5)
    private var spikes: FerrofluidSettings {
        var settings = FerrofluidSettings.default
        settings.style = .spikes
        settings.spikeCount = 12
        return settings
    }

    func testVoiceRaisesTheCrownAndSilenceFlattensIt() {
        var crown = FerrofluidCrown(settings: spikes)
        run(&crown, seconds: 1, drive: .zero)
        XCTAssertLessThan(tallest(crown), 0.25)

        run(&crown, seconds: 1, drive: voice)
        XCTAssertGreaterThan(meanHeight(crown), 0.4)

        run(&crown, seconds: 2, drive: .zero)
        XCTAssertLessThan(tallest(crown), 0.25)
        XCTAssertTrue(crown.drops.isEmpty)
    }

    /// Peaks need a stronger field to rise than to stay up.
    func testPeaksShowHysteresis() {
        let weak = AudioSpectrum(level: 0.17, bass: 0, mid: 0, treble: 0)
        var fromRest = FerrofluidCrown(settings: spikes)
        // Slowly: the push of an abrupt start would lift the peaks by itself.
        for step in 1...120 {
            let level = weak.level * Float(step) / 120
            fromRest.advance(by: 1.0 / 60, drive: AudioSpectrum(level: level, bass: 0, mid: 0, treble: 0), settings: spikes)
        }
        run(&fromRest, seconds: 1, drive: weak)
        var fromVoice = FerrofluidCrown(settings: spikes)
        run(&fromVoice, seconds: 1, drive: voice)
        run(&fromVoice, seconds: 2, drive: weak)

        XCTAssertGreaterThan(meanHeight(fromVoice), meanHeight(fromRest) * 1.2)
    }

    /// Peaks overshoot and swing back, as surface tension and inertia do.
    func testPeaksOvershootWhenAVoiceStarts() {
        var crown = FerrofluidCrown(settings: spikes)
        var highest: Float = 0
        for _ in 0..<30 {
            crown.advance(by: 1.0 / 60, drive: voice, settings: spikes)
            highest = max(highest, meanHeight(crown))
        }
        run(&crown, seconds: 2, drive: voice)
        XCTAssertGreaterThan(highest, meanHeight(crown) * 1.1)
    }

    func testPeaksRepelAndKeepTheirDistance() {
        var crown = FerrofluidCrown(settings: spikes)
        run(&crown, seconds: 3, drive: voice)
        for (index, peak) in crown.peaks.enumerated() {
            for other in crown.peaks[(index + 1)...] {
                XCTAssertGreaterThan(simd_distance(peak.position, other.position), 0.25)
            }
        }
    }

    func testPitchReachesTheCrownFromTheCenterOut() {
        func centerShare(_ drive: AudioSpectrum) -> Float {
            var crown = FerrofluidCrown(settings: spikes)
            run(&crown, seconds: 1, drive: drive)
            let center = crown.peaks.filter { simd_length($0.position) < 0.3 }.map(\.height)
            let rim = crown.peaks.filter { simd_length($0.position) > 0.9 }.map(\.height)
            return average(center) / average(rim)
        }
        let low = centerShare(AudioSpectrum(level: 0.4, bass: 1, mid: 0, treble: 0))
        let high = centerShare(AudioSpectrum(level: 0.4, bass: 0, mid: 0, treble: 1))
        XCTAssertGreaterThan(low, high * 1.2)
    }

    func testAnAbruptSyllableThrowsADropThatComesBack() {
        var settings = spikes
        settings.dropletSensitivity = 2
        var crown = FerrofluidCrown(settings: settings)
        run(&crown, seconds: 0.5, drive: .zero, settings: settings)
        var thrown = 0
        for _ in 0..<30 {
            crown.advance(by: 1.0 / 60, drive: voice, settings: settings)
            thrown = max(thrown, crown.drops.count)
        }
        XCTAssertGreaterThan(thrown, 0)
        run(&crown, seconds: 2, drive: .zero, settings: settings)
        XCTAssertTrue(crown.drops.isEmpty)
    }

    func testMotionDoesNotDependOnTheFrameRate() {
        var fast = FerrofluidCrown(settings: spikes)
        var slow = FerrofluidCrown(settings: spikes)
        for _ in 0..<240 { fast.advance(by: 1.0 / 120, drive: voice, settings: spikes) }
        for _ in 0..<60 { slow.advance(by: 1.0 / 30, drive: voice, settings: spikes) }
        XCTAssertEqual(fast.time, slow.time, accuracy: 0.03)
        XCTAssertEqual(meanHeight(fast), meanHeight(slow), accuracy: 0.05)
    }

    func testAStallIsDroppedInsteadOfReplayed() {
        var crown = FerrofluidCrown(settings: spikes)
        crown.advance(by: 30, drive: voice, settings: spikes)
        XCTAssertLessThan(crown.time, 0.1)
    }

    func testChangingTheLookRebuildsTheCrown() {
        var crown = FerrofluidCrown(settings: spikes)
        let before = crown.peaks.count
        crown.advance(by: 1.0 / 60, drive: .zero, settings: .default)
        XCTAssertNotEqual(crown.peaks.count, before)
        XCTAssertTrue(crown.peaks.allSatisfy { simd_length($0.position) > 0.9 }, "Domes stay on the rim")
    }

    /// The Settings sliders reach every corner of these ranges.
    func testExtremeSettingsStayInsideTheChamber() {
        let loud = AudioSpectrum(level: 1, bass: 1, mid: 1, treble: 1)
        for style in FerrofluidStyle.allCases {
            for core in [Float(0.05), 0.4] {
                for reach in [Float(0.1), 1.2] {
                    for viscosity in [Float(0.005), 0.12] {
                        for gain in [Float(0.2), 3] {
                            let settings = FerrofluidSettings(
                                coreSize: core, reach: reach, spikiness: 8, viscosity: viscosity, speed: 3,
                                spikeCount: 14, coreSensitivity: gain, dropletSensitivity: gain, style: style
                            )
                            var crown = FerrofluidCrown(settings: settings)
                            let name = "\(style) core \(core) reach \(reach) viscosity \(viscosity) gain \(gain)"
                            for frame in 0..<60 {
                                crown.advance(by: 1.0 / 60, drive: frame % 12 < 6 ? loud : .zero, settings: settings)
                                let tips = crown.peakShapes(settings: settings).map { simd_length(SIMD2($0.tip.x, $0.tip.y)) }
                                let drops = crown.dropShapes.map { simd_length(SIMD2($0.x, $0.y)) + $0.w }
                                let farthest = (tips + drops).max() ?? 0
                                XCTAssertTrue(farthest.isFinite && (tips + drops).allSatisfy(\.isFinite), name)
                                XCTAssertLessThanOrEqual(farthest, FerrofluidCrown.chamberRadius + 0.001, name)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Coil

    func testCoilStaysExpressiveAtHighSensitivity() {
        let soft = FerrofluidCoil.drive(level: 0.3, spectrum: AudioSpectrum(level: 0.3, bass: 0.1, mid: 0.1, treble: 0), gain: 3)
        let loud = FerrofluidCoil.drive(level: 0.9, spectrum: AudioSpectrum(level: 0.9, bass: 0.3, mid: 0.3, treble: 0.1), gain: 3)
        XCTAssertLessThan(loud.level, 1)
        XCTAssertGreaterThan(loud.level, soft.level * 1.4)
        XCTAssertEqual(FerrofluidCoil.drive(level: 0, spectrum: .zero, gain: 3), .zero)
    }

    private func run(
        _ crown: inout FerrofluidCrown, seconds: Float, drive: AudioSpectrum, settings: FerrofluidSettings? = nil
    ) {
        for _ in 0..<Int(seconds * 60) { crown.advance(by: 1.0 / 60, drive: drive, settings: settings ?? spikes) }
    }

    private func average(_ values: [Float]) -> Float { values.reduce(0, +) / Float(max(1, values.count)) }
    private func meanHeight(_ crown: FerrofluidCrown) -> Float { average(crown.peaks.map(\.height)) }
    private func tallest(_ crown: FerrofluidCrown) -> Float { crown.peaks.map(\.height).max() ?? 0 }
}
