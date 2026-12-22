import Foundation
import simd

/// A thin layer of ferrofluid held by a magnet, seen from above.
///
/// The liquid is a set of particles. Everything on screen comes out of the forces
/// between them; nothing follows a scripted path:
/// - Pressure and cohesion (double density relaxation, Clavet et al. 2005) keep
///   the volume constant, pull the surface round and let drops neck, split and merge.
/// - A magnet at the center holds the liquid together.
/// - The voice drives a coil. The field magnetizes the liquid (Langevin law, so it
///   saturates) and parallel dipoles repel each other. When that beats cohesion the
///   blob grows fingers and throws drops; in silence it gathers again.
/// - Above a critical field the surface breaks into spikes (Rosensweig instability).
///
/// Positions live in the unit disk of the chamber.
struct FerrofluidSimulation {
    static let particleCount = 72
    /// The liquid never touches the edge of the chamber.
    static let wallRadius: Float = 0.80

    private static let substep: Float = 1.0 / 120.0
    private static let maxSubsteps = 5

    private(set) var positions: [SIMD2<Float>]
    private(set) var velocities: [SIMD2<Float>]
    /// Coil current per band, 0...1.
    private(set) var field = AudioSpectrum.zero
    /// Height of the surface spikes, 0...1.
    private(set) var spikeHeight: Float = 0
    private(set) var time: Float = 0

    private var spikeVelocity: Float = 0
    private var pendingTime: Float = 0
    private var previous: [SIMD2<Float>]

    init(settings: FerrofluidSettings = .default) {
        let count = Self.particleCount
        let radius = Self.restRadius(settings)
        // A sunflower layout is already close to the resting blob.
        positions = (0..<count).map { index in
            let r = radius * (Float(index) + 0.5).squareRoot() / Float(count).squareRoot()
            let angle = Float(index) * 2.399_963
            return SIMD2(cos(angle), sin(angle)) * r
        }
        velocities = Array(repeating: .zero, count: count)
        previous = positions
    }

    /// Radius of the round blob in silence.
    static func restRadius(_ settings: FerrofluidSettings) -> Float {
        min(0.52, max(0.12, settings.coreSize * 1.9 + 0.03))
    }

    static func spacing(_ settings: FerrofluidSettings) -> Float {
        restRadius(settings) * (Float.pi / Float(particleCount)).squareRoot()
    }

    /// Reach of the forces between neighbors, and the radius each one is drawn with.
    static func kernelRadius(_ settings: FerrofluidSettings) -> Float { spacing(settings) * 2.7 }

    /// Langevin function: how strongly the liquid magnetizes, saturating at 1.
    static func magnetization(_ field: Float) -> Float {
        let x = field * 6
        guard x > 0.01 else { return x / 3 }
        return 1 / tanh(x) - 1 / x
    }

    /// Advances by `elapsed` seconds in fixed steps, so the liquid behaves the same
    /// at any frame rate.
    mutating func advance(by elapsed: Float, drive: AudioSpectrum, settings: FerrofluidSettings) {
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

    private mutating func step(drive: AudioSpectrum, settings: FerrofluidSettings) {
        let dt = Self.substep
        time += dt * max(0.08, settings.speed)
        updateCoil(drive, dt: dt)
        updateSpikes(settings, dt: dt)
        applyForces(settings, dt: dt)
        applyViscosity(settings, dt: dt)
        for i in positions.indices {
            previous[i] = positions[i]
            positions[i] += velocities[i] * dt
        }
        relaxDensity(settings, dt: dt)
        collideWithWall()
        for i in positions.indices { velocities[i] = (positions[i] - previous[i]) / dt }
    }

    /// A coil resists changes in current: quick to charge, slower to let go.
    private mutating func updateCoil(_ drive: AudioSpectrum, dt: Float) {
        func follow(_ current: Float, _ target: Float) -> Float {
            let goal = min(1, max(0, target))
            let tau: Float = goal > current ? 0.028 : 0.13
            let next = current + (goal - current) * (1 - exp(-dt / tau))
            return next < 0.0005 && goal == 0 ? 0 : next
        }
        field = AudioSpectrum(
            level: follow(field.level, drive.level),
            bass: follow(field.bass, drive.bass),
            mid: follow(field.mid, drive.mid),
            treble: follow(field.treble, drive.treble)
        )
    }

    private mutating func updateSpikes(_ settings: FerrofluidSettings, dt: Float) {
        let critical: Float = 0.16
        let h = min(1, (0.6 * field.level + 0.25 * field.treble + 0.25 * field.mid) * settings.coreSensitivity)
        let goal = h > critical ? ((h * h - critical * critical) / (1 - critical * critical)).squareRoot() : 0
        let omega: Float = 26
        spikeVelocity += (omega * omega * (goal - spikeHeight) - 2 * 0.55 * omega * spikeVelocity) * dt
        spikeHeight = max(0, spikeHeight + spikeVelocity * dt)
    }

    private mutating func applyForces(_ settings: FerrofluidSettings, dt: Float) {
        let h = Self.kernelRadius(settings)
        let rest = Self.restRadius(settings)
        let magnetization = Self.magnetization(
            min(1, (0.55 * field.level + 0.45 * field.bass) * settings.dropletSensitivity)
        )
        // Loud bass weakens the hold for a moment, so the whole blob swells.
        let hold = Tuning.hold * (1 - 0.45 * min(1, field.bass * settings.coreSensitivity))
        // Under a sharp field the energy goes into spikes and the body stays whole.
        let style: Float = settings.style == .spikes ? 0.4 : 1
        let dipole = Tuning.dipole * style * magnetization * magnetization
            * (0.35 + settings.reach) * rest * rest * rest / Float(Self.particleCount)
        let softening = h * h * 0.35

        var forces = [SIMD2<Float>](repeating: .zero, count: positions.count)
        for i in positions.indices {
            let p = positions[i]
            let r = max(simd_length(p), 0.0001)
            let radial = p / r
            forces[i] -= p * hold

            // Uneven coils: slow lobes follow the vowels, quick ripples the consonants.
            let angle = atan2(p.y, p.x)
            // The fringe field acts on the rim; the core stays under the magnet.
            let edge = min(1, r / rest)
            let lobes = cos(3 * angle - time * 0.9) + 0.7 * cos(2 * angle + time * 0.6 + 1.3)
            let ripples = cos(7 * angle + time * 9)
            let idle = 0.35 * cos(2 * angle - time * 0.7) + 0.25 * cos(3 * angle + time * 0.45)
            let pull = Tuning.lobes * field.mid * settings.dropletSensitivity * lobes
                + Tuning.ripples * field.treble * settings.dropletSensitivity * ripples
                + Tuning.idle * idle
            forces[i] += radial * (pull * edge)

            if dipole > 0 {
                for j in (i + 1)..<max(i + 1, positions.count) {
                    let d = p - positions[j]
                    let rr = simd_length_squared(d) + softening
                    let push = d * (dipole / (rr * rr))
                    forces[i] += push * (edge * edge)
                    let otherEdge = min(1, simd_length(positions[j]) / rest)
                    forces[j] -= push * (otherEdge * otherEdge)
                }
            }
        }
        // The carrier liquid around the drops slows them down.
        let drag = exp(-(Tuning.drag + settings.viscosity * 20) * dt)
        for i in positions.indices { velocities[i] = (velocities[i] + forces[i] * dt) * drag }
    }

    /// Neighbors drag each other along, so the liquid moves as one body.
    private mutating func applyViscosity(_ settings: FerrofluidSettings, dt: Float) {
        let h = Self.kernelRadius(settings)
        let strength = min(0.5, (4 + settings.viscosity * 120) * dt)
        for i in positions.indices {
            for j in (i + 1)..<max(i + 1, positions.count) {
                let d = positions[j] - positions[i]
                let rr = simd_length_squared(d)
                guard rr < h * h, rr > 1e-10 else { continue }
                let r = rr.squareRoot()
                let direction = d / r
                let approach = simd_dot(velocities[i] - velocities[j], direction)
                let impulse = direction * (approach * strength * (1 - r / h) * 0.5)
                velocities[i] -= impulse
                velocities[j] += impulse
            }
        }
    }

    private mutating func relaxDensity(_ settings: FerrofluidSettings, dt: Float) {
        let h = Self.kernelRadius(settings)
        let ratio = h / Self.spacing(settings)
        let restDensity = Float.pi / 6 * ratio * ratio * Tuning.packing
        // Scaling with the kernel keeps the behavior equal for every blob size.
        let scale = dt * dt * h
        // A magnetized surface is easier to tear.
        let cohesion = Tuning.cohesion * (1 - 0.5 * min(1, 0.5 * (field.level + field.mid)))
        for i in positions.indices {
            var density: Float = 0
            var near: Float = 0
            for j in positions.indices where j != i {
                let rr = simd_length_squared(positions[j] - positions[i])
                guard rr < h * h else { continue }
                let q = 1 - rr.squareRoot() / h
                density += q * q
                near += q * q * q
            }
            let excess = density - restDensity
            let pressure = excess * (excess > 0 ? Tuning.stiffness : cohesion)
            let nearPressure = Tuning.nearStiffness * near
            var own = SIMD2<Float>.zero
            for j in positions.indices where j != i {
                let d = positions[j] - positions[i]
                let rr = simd_length_squared(d)
                guard rr < h * h, rr > 1e-10 else { continue }
                let r = rr.squareRoot()
                let q = 1 - r / h
                let push = d / r * (scale * (pressure * q + nearPressure * q * q) * 0.5)
                positions[j] += push
                own -= push
            }
            positions[i] += own
        }
    }

    private mutating func collideWithWall() {
        for i in positions.indices {
            let r = simd_length(positions[i])
            guard r > Self.wallRadius else { continue }
            positions[i] *= Self.wallRadius / r
        }
    }

    private enum Tuning {
        static let hold: Float = 14
        static let dipole: Float = 92
        static let lobes: Float = 13
        static let ripples: Float = 9
        static let idle: Float = 1.6
        static let drag: Float = 3.2
        static let packing: Float = 0.95
        static let stiffness: Float = 260
        static let cohesion: Float = 190
        static let nearStiffness: Float = 420
    }
}
