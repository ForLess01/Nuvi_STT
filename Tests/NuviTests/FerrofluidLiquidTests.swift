import simd
import XCTest
@testable import Nuvi

final class FerrofluidLiquidTests: XCTestCase {
    private let voice = AudioSpectrum(level: 0.6, bass: 0.6, mid: 0.4, treble: 0.2, bands: SIMD8(0.3, 0.9, 0.7, 0.4, 0.2, 0.1, 0, 0))

    func testSilenceKeepsOneRoundPoolInTheCenter() {
        var liquid = FerrofluidLiquid()
        run(&liquid, seconds: 3, drive: .zero)
        XCTAssertLessThan(simd_length(center(liquid)), 0.03)
        XCTAssertLessThan(elongation(liquid), 1.1)
        XCTAssertEqual(bodies(liquid), 1)
        XCTAssertLessThan(speed(liquid), 0.05)
        XCTAssertEqual(outerRadius(liquid), FerrofluidLiquid.restRadius(.default), accuracy: 0.06)
    }

    func testVoicePullsThePoolOutOfShapeAndSilenceGathersIt() {
        var liquid = FerrofluidLiquid()
        run(&liquid, seconds: 1, drive: .zero)
        var stretched: Float = 1
        for frame in 0..<120 {
            liquid.advance(by: 1.0 / 60, drive: frame % 20 < 10 ? voice : .zero, settings: .default)
            stretched = max(stretched, elongation(liquid))
        }
        XCTAssertGreaterThan(stretched, 1.5)

        run(&liquid, seconds: 5, drive: .zero)
        XCTAssertLessThan(elongation(liquid), 1.1)
        XCTAssertEqual(bodies(liquid), 1)
    }

    /// The same sound twice must not draw the same figure twice.
    func testTwoEqualSyllablesLookDifferent() {
        var liquid = FerrofluidLiquid()
        func syllable() -> [SIMD2<Float>] {
            run(&liquid, seconds: 0.25, drive: voice)
            let shape = liquid.positions
            run(&liquid, seconds: 5, drive: .zero)
            return shape
        }
        let first = syllable(), second = syllable()
        XCTAssertGreaterThan(difference(first, second), 0.15)
    }

    /// Each pitch has a coil of its own, so the shape shows what sounds, not only how loud.
    func testDifferentPitchesPullTheLiquidElsewhere() {
        func shape(band: Int) -> SIMD2<Float> {
            var bands = SIMD8<Float>.zero
            bands[band] = 1
            var liquid = FerrofluidLiquid()
            run(&liquid, seconds: 0.3, drive: AudioSpectrum(level: 0.5, bass: 0, mid: 0, treble: 0, bands: bands))
            return center(liquid)
        }
        let centers = (0..<8).map(shape)
        for (index, first) in centers.enumerated() {
            XCTAssertGreaterThan(simd_length(first), 0.08, "band \(index)")
            for second in centers[(index + 1)...] { XCTAssertGreaterThan(simd_distance(first, second), 0.04) }
        }
    }

    /// The shape has to keep up with syllables, five of them per second.
    func testShapeFollowsTheRhythmOfTheSound() {
        var liquid = FerrofluidLiquid()
        var sound: [Float] = [], shape: [Float] = []
        for frame in 0..<240 {
            let envelope = pow(max(0, sin(Float(frame) / 60 * 2 * .pi * 2.5)), 2)
            var drive = AudioSpectrum(level: envelope, bass: 0, mid: 0, treble: 0)
            drive.bands = voice.bands * envelope
            liquid.advance(by: 1.0 / 60, drive: drive, settings: .default)
            sound.append(envelope)
            shape.append(outerRadius(liquid))
        }
        let best = (0...9).map { correlation(Array(sound.dropLast($0)), Array(shape.dropFirst($0))) }.max() ?? 0
        XCTAssertGreaterThan(best, 0.7, "The liquid must answer within 150 ms")
    }

    func testMotionIsRepeatableAndDoesNotDependOnTheFrameRate() {
        var fast = FerrofluidLiquid(), slow = FerrofluidLiquid()
        for _ in 0..<60 { fast.advance(by: 1.0 / 120, drive: voice, settings: .default) }
        for _ in 0..<30 { slow.advance(by: 1.0 / 60, drive: voice, settings: .default) }
        XCTAssertEqual(fast.time, slow.time, accuracy: 0.02)
        XCTAssertLessThan(difference(fast.positions, slow.positions), 0.08)
    }

    func testAStallIsDroppedInsteadOfReplayed() {
        var liquid = FerrofluidLiquid()
        liquid.advance(by: 30, drive: voice, settings: .default)
        XCTAssertLessThan(liquid.time, 0.1)
    }

    func testCoreSizeResizesTheLiquidWithoutABurst() {
        var liquid = FerrofluidLiquid()
        run(&liquid, seconds: 1, drive: .zero)
        let before = outerRadius(liquid)
        var large = FerrofluidSettings.default
        large.coreSize = 0.4
        liquid.advance(by: 1.0 / 60, drive: .zero, settings: large)
        let growth = FerrofluidLiquid.restRadius(large) / FerrofluidLiquid.restRadius(.default)
        XCTAssertEqual(outerRadius(liquid) / before, growth, accuracy: 0.02)
        XCTAssertLessThan(speed(liquid), 0.5)
    }

    /// The Settings sliders reach every corner of these ranges.
    func testExtremeSettingsStayInsideTheChamber() {
        let loud = AudioSpectrum(level: 1, bass: 1, mid: 1, treble: 1, bands: SIMD8(repeating: 1))
        for core in [Float(0.05), 0.4] {
            for reach in [Float(0.1), 1.2] {
                for viscosity in [Float(0.005), 0.12] {
                    for gain in [Float(0.2), 3] {
                        let settings = FerrofluidSettings(
                            coreSize: core, reach: reach, spikiness: 8, viscosity: viscosity, speed: 3,
                            spikeCount: 14, coreSensitivity: gain, dropletSensitivity: gain
                        )
                        var liquid = FerrofluidLiquid(settings: settings)
                        for frame in 0..<30 {
                            liquid.advance(by: 1.0 / 60, drive: frame % 12 < 6 ? loud : .zero, settings: settings)
                        }
                        let radii = liquid.positions.map { simd_length($0) }
                        let name = "core \(core) reach \(reach) viscosity \(viscosity) gain \(gain)"
                        XCTAssertTrue(radii.allSatisfy(\.isFinite), name)
                        XCTAssertLessThanOrEqual(radii.max() ?? 0, FerrofluidLiquid.wallRadius + 0.001, name)
                    }
                }
            }
        }
    }

    // MARK: Measures

    private func run(_ liquid: inout FerrofluidLiquid, seconds: Float, drive: AudioSpectrum) {
        for _ in 0..<Int(seconds * 60) { liquid.advance(by: 1.0 / 60, drive: drive, settings: .default) }
    }

    private func correlation(_ a: [Float], _ b: [Float]) -> Float {
        let meanA = a.reduce(0, +) / Float(a.count), meanB = b.reduce(0, +) / Float(b.count)
        var ab: Float = 0, aa: Float = 0, bb: Float = 0
        for (x, y) in zip(a, b) {
            ab += (x - meanA) * (y - meanB)
            aa += (x - meanA) * (x - meanA)
            bb += (y - meanB) * (y - meanB)
        }
        return ab / max(1e-9, (aa * bb).squareRoot())
    }

    private func center(_ liquid: FerrofluidLiquid) -> SIMD2<Float> {
        liquid.positions.reduce(.zero, +) / Float(liquid.positions.count)
    }

    private func speed(_ liquid: FerrofluidLiquid) -> Float {
        liquid.velocities.map { simd_length($0) }.reduce(0, +) / Float(liquid.velocities.count)
    }

    private func outerRadius(_ liquid: FerrofluidLiquid) -> Float {
        let middle = center(liquid)
        return liquid.positions.map { simd_distance($0, middle) }.max() ?? 0
    }

    /// Long axis over short axis; 1 is round.
    private func elongation(_ liquid: FerrofluidLiquid) -> Float {
        let middle = center(liquid)
        var xx: Float = 0, yy: Float = 0, xy: Float = 0
        for position in liquid.positions {
            let d = position - middle
            xx += d.x * d.x
            yy += d.y * d.y
            xy += d.x * d.y
        }
        let mean = (xx + yy) / 2
        let spread = ((xx - yy) * (xx - yy) / 4 + xy * xy).squareRoot()
        return ((mean + spread) / max(mean - spread, 1e-6)).squareRoot()
    }

    /// Separate drops: groups of particles closer than what is drawn as joined.
    private func bodies(_ liquid: FerrofluidLiquid) -> Int {
        let reach = FerrofluidLiquid.spacing(.default) * 2
        var pending = Set(liquid.positions.indices), count = 0
        while let start = pending.popFirst() {
            count += 1
            var front = [start]
            while let current = front.popLast() {
                let near = pending.filter { simd_distance(liquid.positions[$0], liquid.positions[current]) < reach }
                pending.subtract(near)
                front.append(contentsOf: near)
            }
        }
        return count
    }

    /// Share of a coarse grid covered by only one of the two shapes.
    private func difference(_ first: [SIMD2<Float>], _ second: [SIMD2<Float>]) -> Float {
        func cells(_ points: [SIMD2<Float>]) -> Set<SIMD2<Int32>> {
            Set(points.map { SIMD2(Int32(($0.x * 10).rounded()), Int32(($0.y * 10).rounded())) })
        }
        let a = cells(first), b = cells(second)
        return Float(a.symmetricDifference(b).count) / Float(max(1, a.union(b).count))
    }
}
