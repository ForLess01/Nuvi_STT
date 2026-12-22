import Foundation
import simd

/// A pool of ferrofluid seen from above, as a real liquid: a fixed amount of matter
/// with pressure, surface tension, viscosity and inertia.
///
/// Nothing here describes a shape. A magnet under the center holds the pool, and the
/// sound powers eight coils under the dish, one per band of pitch, that wander slowly.
/// The liquid runs toward the pitches that sound and falls back when they stop, so its
/// shape is the sound itself: each vowel or note pulls it another way.
///
/// Pressure and surface tension come from double density relaxation (Clavet et al.
/// 2005): crowded particles push apart and those at the surface get pulled back in.
/// Positions live in the unit disk of the chamber.
struct FerrofluidLiquid {
    static let particleCount = 260
    static let wallRadius: Float = 0.86

    private static let substep: Float = 1.0 / 120.0
    private static let maxSubsteps = 5
    /// Neighbors within this many particle spacings interact.
    private static let reachInSpacings: Float = 2.3

    private(set) var positions: [SIMD2<Float>]
    private(set) var velocities: [SIMD2<Float>]
    private(set) var time: Float = 0

    private var coil = FerrofluidCoil()
    private var previous: [SIMD2<Float>]
    private var spacing: Float
    private var pendingTime: Float = 0
    private var lastField = SIMD8<Float>.zero

    init(settings: FerrofluidSettings = .default) {
        spacing = Self.spacing(settings)
        positions = Self.lattice(count: Self.particleCount, spacing: spacing)
        velocities = Array(repeating: .zero, count: positions.count)
        previous = positions
    }

    // MARK: Look

    /// Radius of the round pool in silence.
    static func restRadius(_ settings: FerrofluidSettings) -> Float {
        min(0.50, max(0.30, 0.28 + 0.50 * settings.coreSize))
    }

    /// The magnet packs the calm liquid tighter than the free lattice.
    private static let packing: Float = 0.8

    /// Distance between particles in liquid that nothing squeezes.
    static func spacing(_ settings: FerrofluidSettings) -> Float {
        restRadius(settings) / packing * (Float.pi / (0.866 * Float(particleCount))).squareRoot()
    }

    /// Radius each particle is drawn with. Wide enough to hide the particles.
    static func drawRadius(_ settings: FerrofluidSettings) -> Float { spacing(settings) * drawSpacings }
    private static let drawSpacings: Float = 2.9

    /// Value of the drawn field inside undisturbed liquid.
    static let restField: Float = .pi * drawSpacings * drawSpacings / (4 * 0.866 * packing * packing)

    private static func lattice(count: Int, spacing: Float) -> [SIMD2<Float>] {
        var points: [SIMD2<Float>] = []
        for row in -20...20 {
            for column in -20...20 {
                let x = Float(column) + (row.isMultiple(of: 2) ? 0 : 0.5)
                points.append(SIMD2(x, Float(row) * 0.866) * spacing)
            }
        }
        return Array(points.sorted { simd_length_squared($0) < simd_length_squared($1) }.prefix(count))
    }

    // MARK: Motion

    /// Advances in fixed steps, so the liquid behaves the same at any frame rate.
    mutating func advance(by elapsed: Float, drive: AudioSpectrum, settings: FerrofluidSettings) {
        resize(to: Self.spacing(settings))
        pendingTime += max(0, elapsed)
        var steps = 0
        while pendingTime >= Self.substep, steps < Self.maxSubsteps {
            step(drive: drive, settings: settings)
            pendingTime -= Self.substep
            steps += 1
        }
        // After a stall, drop the backlog instead of fast-forwarding through it.
        if steps == Self.maxSubsteps { pendingTime = 0 }
    }

    /// The core size slider scales the liquid as it is, instead of blowing it up.
    private mutating func resize(to newSpacing: Float) {
        guard newSpacing != spacing else { return }
        for i in positions.indices { positions[i] *= newSpacing / spacing }
        spacing = newSpacing
    }

    private mutating func step(drive: AudioSpectrum, settings: FerrofluidSettings) {
        let dt = Self.substep
        time += dt * (0.4 + 0.6 * settings.speed)
        coil.update(drive, dt: dt)
        applyMagnets(settings, dt: dt)
        let pairs = neighbors(settings)
        applyViscosity(pairs, settings: settings, dt: dt)
        for i in positions.indices {
            previous[i] = positions[i]
            positions[i] += velocities[i] * dt
        }
        relaxDensity(pairs, settings: settings, dt: dt)
        collideWithWall()
        for i in positions.indices { velocities[i] = (positions[i] - previous[i]) / dt }
    }

    /// Neighboring pitches sit far apart, a golden angle from each other, and their
    /// incommensurate drifts never bring the arrangement back.
    private func coilPosition(_ band: Int, distance: Float) -> SIMD2<Float> {
        let phase = Float(band) * 2.399963
        let angle = phase + 0.8 * sin(time * 0.31 + phase) + 0.6 * sin(time * 0.53 + 2 * phase)
        let radius = distance * (0.9 + 0.2 * sin(time * 0.43 + 3 * phase))
        return SIMD2(cos(angle), sin(angle)) * radius
    }

    private mutating func applyMagnets(_ settings: FerrofluidSettings, dt: Float) {
        let pull = Tuning.coil * settings.coreSensitivity.squareRoot()
        let throwing = Tuning.kick * settings.dropletSensitivity.squareRoot()
        let distance = 0.34 + 0.26 * min(1, settings.reach)
        let currents = coil.field.bands
        var coils: [(center: SIMD2<Float>, strength: Float)] = []
        var jolt = SIMD2<Float>.zero
        for band in 0..<8 {
            // A band that starts to sound also throws the liquid toward its coil.
            let onset = max(0, currents[band] - lastField[band]) / dt
            guard currents[band] > 0.01 || onset > 0 else { continue }
            let center = coilPosition(band, distance: distance)
            coils.append((center, pull * currents[band]))
            jolt += center / distance * onset
        }
        lastField = currents
        jolt *= throwing / max(1, simd_length(jolt) / Tuning.strongestOnset)

        let hold = Tuning.hold * (1 - 0.3 * coil.field.level)
        let drag = exp(-(Tuning.drag + settings.viscosity * 14) * dt)
        for i in positions.indices {
            let p = positions[i]
            var force = jolt * max(0, 0.4 + simd_dot(p, jolt) / max(simd_length(jolt), 1e-4))
            force -= p * (hold / (1 + 2 * simd_length_squared(p)))
            for coil in coils {
                let d = coil.center - p
                force += d * (coil.strength * exp(-simd_length_squared(d) / (2 * 0.24 * 0.24)))
            }
            // The carrier fluid wets the glass, so the liquid slides back before touching it.
            let r = simd_length(p)
            if r > 0.60 { force -= p / r * (Tuning.wall * (r - 0.60)) }
            velocities[i] = (velocities[i] + force * dt) * drag
        }
    }

    private struct Pair {
        var i: Int32
        var j: Int32
    }

    private func neighbors(_ settings: FerrofluidSettings) -> [Pair] {
        // A margin keeps the list valid while the step moves the particles.
        let h = Self.spacing(settings) * Self.reachInSpacings * 1.1
        var pairs: [Pair] = []
        pairs.reserveCapacity(positions.count * 12)
        positions.withUnsafeBufferPointer { p in
            for i in 0..<p.count {
                for j in (i + 1)..<max(i + 1, p.count) where simd_distance_squared(p[i], p[j]) < h * h {
                    pairs.append(Pair(i: Int32(i), j: Int32(j)))
                }
            }
        }
        return pairs
    }

    /// Neighbors drag each other along, so the liquid moves as one body.
    private mutating func applyViscosity(_ pairs: [Pair], settings: FerrofluidSettings, dt: Float) {
        let h = Self.spacing(settings) * Self.reachInSpacings
        let friction = min(0.45, (Tuning.viscosity + settings.viscosity * 90) * dt) * 0.5
        for pair in pairs {
            let i = Int(pair.i), j = Int(pair.j)
            let q = 1 - simd_distance(positions[i], positions[j]) / h
            guard q > 0 else { continue }
            let impulse = (velocities[i] - velocities[j]) * (friction * q)
            velocities[i] -= impulse
            velocities[j] += impulse
        }
    }

    /// Keeps the volume: crowded liquid pushes apart, stretched liquid pulls together.
    private mutating func relaxDensity(_ pairs: [Pair], settings: FerrofluidSettings, dt: Float) {
        let h = Self.spacing(settings) * Self.reachInSpacings
        var density = [Float](repeating: 0, count: positions.count)
        var near = density
        for pair in pairs {
            let i = Int(pair.i), j = Int(pair.j)
            let q = 1 - simd_distance(positions[i], positions[j]) / h
            guard q > 0 else { continue }
            density[i] += q * q
            density[j] += q * q
            near[i] += q * q * q
            near[j] += q * q * q
        }
        let scale = dt * dt * h * 0.5
        var moves = [SIMD2<Float>](repeating: .zero, count: positions.count)
        for pair in pairs {
            let i = Int(pair.i), j = Int(pair.j)
            let d = positions[j] - positions[i]
            let r = max(simd_length(d), 1e-5)
            let q = 1 - r / h
            guard q > 0 else { continue }
            let excess = density[i] + density[j] - 2 * Self.restDensity
            let pressure = Tuning.stiffness * excess * (excess < 0 ? Tuning.cohesion : 1)
            let push = d / r * (scale * (pressure * q + Tuning.nearStiffness * (near[i] + near[j]) * q * q))
            moves[i] -= push
            moves[j] += push
        }
        for i in positions.indices { positions[i] += moves[i] }
    }

    /// The rest density that makes a hexagonal lattice at the nominal spacing balance.
    private static let restDensity: Float = {
        let h = reachInSpacings
        var density: Float = 0, near: Float = 0, pull: Float = 0, push: Float = 0
        for (r, count) in [(Float(1), Float(6)), (Float(3).squareRoot(), 6), (2, 6)] {
            let q = 1 - r / h
            density += count * q * q
            near += count * q * q * q
            pull += count * q * r
            push += count * q * q * r
        }
        return density + Tuning.nearStiffness / Tuning.stiffness * near * push / pull
    }()

    private mutating func collideWithWall() {
        for i in positions.indices {
            let r = simd_length(positions[i])
            if r > Self.wallRadius { positions[i] *= Self.wallRadius / r }
        }
    }

    private enum Tuning {
        static let hold: Float = 200
        static let coil: Float = 1000
        static let kick: Float = 4
        static let strongestOnset: Float = 25
        static let drag: Float = 10
        static let viscosity: Float = 4
        static let cohesion: Float = 1.6
        static let wall: Float = 220
        static let stiffness: Float = 130
        static let nearStiffness: Float = 260
    }
}
