import Foundation
import simd

/// The Rosensweig instability: a pool of ferrofluid over a magnet that breaks into
/// a crown of peaks.
///
/// - Every peak is a magnetic dipole with mass. Peaks repel each other and settle
///   into the hexagonal order of the real liquid; nobody places them.
/// - A peak needs a critical field to rise and a weaker one to collapse (hysteresis),
///   and swings around its height because surface tension and inertia act as a spring.
/// - Neighbors share the surface, so a syllable travels through the crown as a wave.
/// - A peak that shoots up too fast pinches off a drop. The magnet pulls it back and
///   its impact shakes the crown.
///
/// Peaks live in the unit disk of the pool: 0 is the center, 1 the rim. The voice
/// reaches them by pitch: bass lifts the center, vowels the middle, consonants the rim.
struct FerrofluidCrown {
    struct Peak {
        var position: SIMD2<Float>
        var velocity = SIMD2<Float>.zero
        var height: Float = 0
        var heightVelocity: Float = 0
        var isRaised = false
    }

    struct Drop {
        var position: SIMD2<Float>
        var velocity: SIMD2<Float>
        var radius: Float
    }

    static let maxDrops = 6
    static let chamberRadius: Float = 0.94

    private static let substep: Float = 1.0 / 240.0
    private static let maxSubsteps = 10

    private(set) var peaks: [Peak]
    private(set) var drops: [Drop] = []
    /// Radius of the pool in the chamber.
    private(set) var poolRadius: Float
    private(set) var time: Float = 0

    private var coil = FerrofluidCoil()
    private var poolVelocity: Float = 0
    private var pendingTime: Float = 0
    private var dropCooldown: Float = 0
    private var rimCount: Int
    private var style: FerrofluidStyle

    init(settings: FerrofluidSettings = .default) {
        rimCount = Self.rimCount(settings)
        style = settings.style
        peaks = Self.makePeaks(rim: rimCount, style: style)
        poolRadius = Self.restRadius(settings)
    }

    // MARK: Look

    static func rimCount(_ settings: FerrofluidSettings) -> Int {
        // Rounded domes need more room than spikes.
        let count = settings.style == .spikes ? settings.spikeCount : settings.spikeCount * 0.65
        return min(14, max(3, Int(count.rounded())))
    }

    static func restRadius(_ settings: FerrofluidSettings) -> Float {
        min(0.48, max(0.34, 0.34 + 0.35 * settings.coreSize))
    }

    /// Tallest peak, in chamber units.
    static func reach(_ settings: FerrofluidSettings) -> Float {
        min(0.46, 0.17 + 0.27 * settings.reach) * (settings.style == .spikes ? 1 : 0.8)
    }

    /// Spikes form hexagonal shells: each ring inward holds six less, down to one in
    /// the center. Domes stay on the rim and leave the middle smooth.
    private static func makePeaks(rim: Int, style: FerrofluidStyle) -> [Peak] {
        var rings = [rim]
        if style == .spikes {
            while let last = rings.last, last > 9 { rings.append(last - 6) }
            if rings[rings.count - 1] > 3 { rings.append(1) }
        }
        return rings.enumerated().flatMap { index, count -> [Peak] in
            let radius = count == 1 ? 0 : 1 - Float(index) / Float(rings.count)
            return (0..<count).map { item in
                let angle = (Float(item) + 0.5 * Float(index % 2)) / Float(count) * 2 * .pi
                return Peak(position: SIMD2(cos(angle), sin(angle)) * radius)
            }
        }
    }

    // MARK: Motion

    mutating func advance(by elapsed: Float, drive: AudioSpectrum, settings: FerrofluidSettings) {
        if Self.rimCount(settings) != rimCount || settings.style != style {
            rimCount = Self.rimCount(settings)
            style = settings.style
            peaks = Self.makePeaks(rim: rimCount, style: style)
        }
        pendingTime += max(0, elapsed)
        var steps = 0
        while pendingTime >= Self.substep, steps < Self.maxSubsteps {
            step(drive: drive, settings: settings)
            pendingTime -= Self.substep
            steps += 1
        }
        if steps == Self.maxSubsteps { pendingTime = 0 }
    }

    private mutating func step(drive: AudioSpectrum, settings: FerrofluidSettings) {
        let dt = Self.substep
        time += dt * max(0.08, settings.speed)
        coil.update(drive, dt: dt)
        movePool(settings, dt: dt)
        movePeaks(settings, dt: dt)
        raisePeaks(settings, dt: dt)
        moveDrops(settings, dt: dt)
    }

    /// The pool swells with the bass. Lifting peaks takes liquid from it.
    private mutating func movePool(_ settings: FerrofluidSettings, dt: Float) {
        let gain = settings.coreSensitivity.squareRoot()
        let rest = Self.restRadius(settings)
        let lifted = peaks.map(\.height).reduce(0, +) / Float(max(1, peaks.count))
        let goal = min(0.60, rest * (1 + 0.20 * coil.field.bass * gain + 0.10 * coil.field.level * gain - 0.10 * lifted))
        let omega: Float = 15
        poolVelocity += (omega * omega * (goal - poolRadius) - 2 * 0.42 * omega * poolVelocity) * dt
        poolRadius += poolVelocity * dt
    }

    private mutating func movePeaks(_ settings: FerrofluidSettings, dt: Float) {
        let spacing = 2 * Float.pi / Float(rimCount)
        let drag: Float = 3 + settings.viscosity * 25
        // A slow stir keeps the crown alive; a syllable spins it a little faster.
        let spin = 0.16 * settings.speed * (1 + 2.5 * coil.surge)
        var forces = [SIMD2<Float>](repeating: .zero, count: peaks.count)
        for i in peaks.indices {
            let p = peaks[i].position
            forces[i] += SIMD2(-p.y, p.x) * (spin * drag)
            forces[i] -= p * 1.2
            for j in (i + 1)..<max(i + 1, peaks.count) {
                let d = p - peaks[j].position
                let r = max(0.05, simd_length(d))
                let ratio = spacing / r
                // Taller peaks carry more magnetized liquid and push harder.
                let moment = (0.5 + peaks[i].height) * (0.5 + peaks[j].height)
                let push = d / r * min(60, 7 * moment * ratio * ratio * ratio * ratio)
                forces[i] += push
                forces[j] -= push
            }
        }
        let damping = exp(-drag * dt)
        for i in peaks.indices {
            peaks[i].velocity = (peaks[i].velocity + forces[i] * dt) * damping
            peaks[i].position += peaks[i].velocity * dt
            let r = simd_length(peaks[i].position)
            if r > 1 {
                let outward = peaks[i].position / r
                peaks[i].position = outward
                peaks[i].velocity -= outward * max(0, simd_dot(peaks[i].velocity, outward))
            }
        }
    }

    /// Field at one peak, 0...1.
    private func field(at position: SIMD2<Float>, settings: FerrofluidSettings) -> Float {
        let rho = simd_length(position)
        let angle = atan2(position.y, position.x)
        let low = max(0, 1 - 1.5 * rho)
        let middle = max(0, 1 - 1.8 * abs(rho - 0.55))
        let high = max(0, 2 * rho - 1)
        let bands = coil.field.bass * low + coil.field.mid * middle + coil.field.treble * high
        // No coil is perfectly even, so the crown is never perfectly regular.
        let uneven = 0.80 + 0.24 * sin(2 * angle - time * 0.9) + 0.16 * sin(5 * angle + time * 1.3 + 2)
        let gain = settings.coreSensitivity.squareRoot()
        return min(1, (0.62 * coil.field.level + 0.42 * bands + 0.35 * coil.surge) * uneven * gain)
    }

    private mutating func raisePeaks(_ settings: FerrofluidSettings, dt: Float) {
        let omega = 24 * (0.75 + 0.25 * min(2, settings.speed))
        let damping: Float = 0.26 + settings.viscosity * 1.6
        let spacing = 2 * Float.pi / Float(rimCount)
        let heights = peaks.map(\.height)
        for i in peaks.indices {
            let strength = field(at: peaks[i].position, settings: settings)
            if strength > 0.13 { peaks[i].isRaised = true }
            if strength < 0.06 { peaks[i].isRaised = false }
            let angle = atan2(peaks[i].position.y, peaks[i].position.x)
            // The magnet alone holds low ripples, breathing slowly in silence.
            let ripple = 0.13 + 0.05 * sin(time * 1.1 + 2 * angle)
            let goal = ripple + (peaks[i].isRaised ? 0.87 * strength.squareRoot() * strength.squareRoot().squareRoot() : 0)

            var wave: Float = 0
            var weight: Float = 0
            for j in peaks.indices where j != i {
                let r = simd_distance(peaks[i].position, peaks[j].position) / spacing
                guard r < 1.6 else { continue }
                wave += (heights[j] - heights[i]) * (1.6 - r)
                weight += 1.6 - r
            }
            if weight > 0 { wave /= weight }

            let acceleration = omega * omega * (goal - heights[i] + 0.55 * wave)
                - 2 * damping * omega * peaks[i].heightVelocity
            peaks[i].heightVelocity += acceleration * dt
            peaks[i].height = min(1.25, max(0, heights[i] + peaks[i].heightVelocity * dt))
        }
    }

    private mutating func moveDrops(_ settings: FerrofluidSettings, dt: Float) {
        dropCooldown -= dt
        let threshold = 7.5 / max(0.4, settings.dropletSensitivity.squareRoot())
        if dropCooldown <= 0, drops.count < Self.maxDrops,
           let index = peaks.indices.max(by: { peaks[$0].heightVelocity < peaks[$1].heightVelocity }),
           peaks[index].heightVelocity > threshold, peaks[index].height > 0.55,
           simd_length(peaks[index].position) > 0.6 {
            let outward = simd_normalize(peaks[index].position)
            let tip = poolRadius + Self.reach(settings) * peaks[index].height
            drops.append(Drop(
                position: outward * min(Self.chamberRadius - 0.08, tip),
                velocity: outward * (0.7 + 0.08 * peaks[index].heightVelocity) + peaks[index].velocity * poolRadius,
                radius: 0.038 + 0.018 * min(1, peaks[index].height)
            ))
            // The thread that breaks springs back.
            peaks[index].heightVelocity *= -0.35
            dropCooldown = 0.16
        }

        var landed: [Int] = []
        for i in drops.indices {
            let r = max(0.001, simd_length(drops[i].position))
            let outward = drops[i].position / r
            drops[i].velocity -= outward * (9 * dt)
            drops[i].velocity *= exp(-1.6 * dt)
            drops[i].position += drops[i].velocity * dt
            let limit = Self.chamberRadius - drops[i].radius
            if simd_length(drops[i].position) > limit {
                drops[i].position = outward * limit
                let normal = simd_dot(drops[i].velocity, outward)
                if normal > 0 { drops[i].velocity -= outward * (1.3 * normal) }
            }
            if simd_length(drops[i].position) < poolRadius * 0.92 { landed.append(i) }
        }
        for i in landed.reversed() {
            let impact = drops[i].position / poolRadius
            for j in peaks.indices {
                let distance = simd_distance(peaks[j].position, impact)
                peaks[j].heightVelocity -= 5 * max(0, 1 - distance / 0.6)
            }
            drops.remove(at: i)
        }
    }
}

// MARK: - Geometry

extension FerrofluidCrown {
    /// Mirrors `Peak` in the shader.
    struct PeakShape {
        var base: SIMD4<Float>
        var tip: SIMD4<Float>
    }

    /// How the surface closes over the peaks: hollow cones or round domes.
    struct Surface {
        var sharpness: Float
        var blend: Float
        var tipRadius: Float
        var maxBaseRadius: Float
        /// Where a peak starts, as a part of the way from the center to the surface.
        /// Domes grow from deep inside, so they swell out without an edge.
        var root: Float

        init(_ settings: FerrofluidSettings) {
            switch settings.style {
            case .spikes:
                sharpness = 0.9 + settings.spikiness * 0.16
                blend = 0.010 + settings.viscosity * 0.10
                tipRadius = 0.014
                maxBaseRadius = 0.15
                root = 0.86
            case .organic:
                sharpness = 1
                blend = 0.060 + settings.viscosity * 0.15
                tipRadius = 0.105
                maxBaseRadius = 0.06
                root = 0.35
            }
        }
    }

    /// Peaks follow the field lines: upright over the magnet, fanning out at the rim.
    func peakShapes(settings: FerrofluidSettings) -> [PeakShape] {
        let reach = Self.reach(settings)
        let look = Surface(settings)
        let width = min(look.maxBaseRadius, poolRadius * .pi / Float(Self.rimCount(settings)) * 0.80)
        return peaks.map { peak in
            let rho = simd_length(peak.position)
            let outward = rho > 0.001 ? peak.position / rho : .zero
            let lean = rho * 1.42
            let direction = SIMD3(outward.x * sin(lean), outward.y * sin(lean), cos(lean))
            // Where that field line leaves the flattened pool.
            let surface = poolRadius / simd_length(direction * SIMD3(1, 1, 1 / 0.62))
            let start = surface * look.root
            // The rim fans out farther than the middle rises.
            let height = surface - start + reach * peak.height * (0.72 + 0.28 * rho)
            let length = min(height, Self.chamberRadius - 0.01 - look.tipRadius - start)
            return PeakShape(
                base: SIMD4(direction * start, width),
                tip: SIMD4(direction * (start + length), 0)
            )
        }
    }

    var dropShapes: [SIMD4<Float>] {
        drops.map { SIMD4($0.position.x, $0.position.y, 0, $0.radius) }
    }
}
