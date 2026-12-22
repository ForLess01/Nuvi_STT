import Foundation
import simd

/// A pool of ferrofluid seen from above, as a real liquid: a fixed amount of matter
/// with pressure, surface tension, viscosity and inertia.
///
/// Nothing here describes a shape. A magnet under the center holds the pool, and the
/// voice powers three coils under the dish, one per band of pitch, that wander slowly.
/// The liquid runs toward whichever coil pulls, overshoots, sloshes back, necks and
/// splits, so no two syllables look alike.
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
    private var kick = SIMD2<Float>.zero
    private var isSurging = false
    private var random = SplitMix(state: 0x4E55_5649)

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

    static func spacing(_ settings: FerrofluidSettings) -> Float {
        restRadius(settings) * (Float.pi / (0.866 * Float(particleCount))).squareRoot()
    }

    /// Radius each particle is drawn with. Wide enough to hide the particles.
    static func drawRadius(_ settings: FerrofluidSettings) -> Float { spacing(settings) * 3.4 }

    /// Value of the drawn field inside undisturbed liquid.
    static let restField: Float = .pi * 3.4 * 3.4 / (4 * 0.866)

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
        updateKick()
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

    /// Every syllable jolts the dish in a direction of its own.
    private mutating func updateKick() {
        if coil.surge > 0.16, !isSurging {
            isSurging = true
            let angle = random.next() * 2 * .pi
            kick = SIMD2(cos(angle), sin(angle))
        } else if coil.surge < 0.07 {
            isSurging = false
        }
    }

    private mutating func applyMagnets(_ settings: FerrofluidSettings, dt: Float) {
        let gain = settings.coreSensitivity.squareRoot()
        let distance = 0.30 + 0.26 * min(1, settings.reach)
        // Incommensurate drifts: the arrangement of the coils never repeats.
        func place(_ phase: Float, _ a: Float, _ b: Float) -> SIMD2<Float> {
            let angle = phase + 1.1 * sin(time * a) + 0.9 * sin(time * b + phase)
            let radius = distance * (0.85 + 0.25 * sin(time * (a + b) + 2 * phase))
            return SIMD2(cos(angle), sin(angle)) * radius
        }
        let coils: [(SIMD2<Float>, Float)] = [
            (place(0.4, 0.31, 0.53), coil.field.bass),
            (place(2.6, 0.43, 0.37), coil.field.mid),
            (place(4.5, 0.61, 0.29), coil.field.treble)
        ]
        let jolt = kick * (Tuning.kick * coil.surge * settings.dropletSensitivity.squareRoot())
        let hold = Tuning.hold * (1 - 0.35 * coil.field.level)
        let drag = exp(-(Tuning.drag + settings.viscosity * 14) * dt)
        for i in positions.indices {
            let p = positions[i]
            var force = -p * (hold / (1 + 2 * simd_length_squared(p)))
            for (center, current) in coils {
                let d = center - p
                force += d * (Tuning.coil * gain * current * exp(-simd_length_squared(d) / (2 * 0.27 * 0.27)))
            }
            // The side facing the jolt is thrown; the far side stays with the magnet.
            force += jolt * max(0, 0.25 + simd_dot(p, kick) * 2)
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
        static let hold: Float = 22
        static let coil: Float = 70
        static let kick: Float = 40
        static let drag: Float = 1.6
        static let viscosity: Float = 4
        static let cohesion: Float = 1.6
        static let wall: Float = 160
        static let stiffness: Float = 130
        static let nearStiffness: Float = 260
    }
}

/// A small seeded generator, so a run can be repeated in tests.
private struct SplitMix {
    var state: UInt64

    /// 0..<1
    mutating func next() -> Float {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Float((z ^ (z >> 31)) >> 40) / Float(1 << 24)
    }
}
