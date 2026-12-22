import simd
import XCTest
@testable import Nuvi

final class FerrofluidSimulationTests: XCTestCase {
    private let voice = AudioSpectrum(level: 0.8, bass: 0.8, mid: 0.7, treble: 0.4)

    func testSilenceSettlesIntoOneRoundBlob() {
        var simulation = FerrofluidSimulation()
        run(&simulation, seconds: 2, drive: .zero)

        XCTAssertEqual(drops(simulation), 1)
        XCTAssertLessThan(extent(simulation), FerrofluidSimulation.restRadius(.default) * 1.15)
        XCTAssertEqual(simulation.spikeHeight, 0)
    }

    func testVoiceThrowsDropsAndSilenceGathersThemAgain() {
        var simulation = FerrofluidSimulation()
        run(&simulation, seconds: 1, drive: .zero)
        let resting = spread(simulation)

        run(&simulation, seconds: 1, drive: voice)
        XCTAssertGreaterThan(spread(simulation), resting * 1.3)
        XCTAssertGreaterThan(drops(simulation), 1)

        run(&simulation, seconds: 2, drive: .zero)
        XCTAssertEqual(spread(simulation), resting, accuracy: resting * 0.1)
        XCTAssertEqual(drops(simulation), 1)
    }

    func testMagnetizationGrowsWithTheFieldAndSaturates() {
        let samples = stride(from: Float(0), through: 4, by: 0.25).map(FerrofluidSimulation.magnetization)

        XCTAssertEqual(samples[0], 0)
        XCTAssertEqual(samples, samples.sorted())
        XCTAssertLessThan(samples.last!, 1)
        XCTAssertLessThan(samples[16] - samples[15], samples[1] - samples[0])
    }

    func testSpikesNeedACriticalField() {
        var weak = FerrofluidSimulation()
        run(&weak, seconds: 1, drive: AudioSpectrum(level: 0.12, bass: 0.1, mid: 0.1, treble: 0.05))
        XCTAssertEqual(weak.spikeHeight, 0)

        var strong = FerrofluidSimulation()
        run(&strong, seconds: 1, drive: voice)
        XCTAssertGreaterThan(strong.spikeHeight, 0.4)
    }

    func testMotionDoesNotDependOnTheFrameRate() {
        var fast = FerrofluidSimulation()
        var slow = FerrofluidSimulation()
        for _ in 0..<120 { fast.advance(by: 1.0 / 120, drive: voice, settings: .default) }
        for _ in 0..<30 { slow.advance(by: 1.0 / 30, drive: voice, settings: .default) }

        XCTAssertEqual(fast.time, slow.time, accuracy: 0.03)
        XCTAssertEqual(spread(fast), spread(slow), accuracy: 0.06)
    }

    func testAStallIsDroppedInsteadOfReplayed() {
        var simulation = FerrofluidSimulation()
        simulation.advance(by: 30, drive: voice, settings: .default)
        XCTAssertLessThan(simulation.time, 0.1)
    }

    /// The Settings sliders reach every corner of these ranges.
    func testExtremeSettingsStayInsideTheChamber() {
        for core in [Float(0.05), 0.4] {
            for reach in [Float(0.1), 1.2] {
                for viscosity in [Float(0.005), 0.12] {
                    for gain in [Float(0.2), 3] {
                        let settings = FerrofluidSettings(
                            coreSize: core, reach: reach, spikiness: 8, viscosity: viscosity, speed: 3,
                            spikeCount: 14, coreSensitivity: gain, dropletSensitivity: gain
                        )
                        var simulation = FerrofluidSimulation()
                        run(&simulation, seconds: 0.4, drive: AudioSpectrum(level: 1, bass: 1, mid: 1, treble: 1), settings: settings)
                        let name = "core \(core) reach \(reach) viscosity \(viscosity) gain \(gain)"
                        XCTAssertTrue(simulation.positions.allSatisfy { $0.x.isFinite && $0.y.isFinite }, name)
                        XCTAssertLessThanOrEqual(extent(simulation), FerrofluidSimulation.wallRadius + 0.001, name)
                    }
                }
            }
        }
    }

    private func run(
        _ simulation: inout FerrofluidSimulation, seconds: Float,
        drive: AudioSpectrum, settings: FerrofluidSettings = .default
    ) {
        for _ in 0..<Int(seconds * 60) { simulation.advance(by: 1.0 / 60, drive: drive, settings: settings) }
    }

    private func extent(_ simulation: FerrofluidSimulation) -> Float {
        simulation.positions.map(simd_length).max() ?? 0
    }

    private func spread(_ simulation: FerrofluidSimulation) -> Float {
        let squares = simulation.positions.map(simd_length_squared)
        return (squares.reduce(0, +) / Float(squares.count)).squareRoot()
    }

    /// Groups of particles close enough to be drawn as one body of liquid.
    private func drops(_ simulation: FerrofluidSimulation) -> Int {
        let limit = FerrofluidSimulation.kernelRadius(.default) * 0.75
        var pending = Set(simulation.positions.indices)
        var count = 0
        while let first = pending.popFirst() {
            count += 1
            var stack = [first]
            while let current = stack.popLast() {
                let near = pending.filter {
                    simd_distance(simulation.positions[$0], simulation.positions[current]) < limit
                }
                pending.subtract(near)
                stack.append(contentsOf: near)
            }
        }
        return count
    }
}
