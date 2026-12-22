import Foundation
import simd

/// The electromagnets under the liquid, fed by `FerrofluidEar`.
struct FerrofluidCoil {
    /// Coil current per band, 0...1.
    private(set) var field = AudioSpectrum.zero
    /// How abruptly the voice is rising, 0...1: the start of a syllable.
    private(set) var surge: Float = 0

    private var average: Float = 0

    /// A coil resists changes in current: quick to charge, slower to let go.
    mutating func update(_ drive: AudioSpectrum, dt: Float) {
        func follow(_ current: Float, _ target: Float, rise: Float = 0.022, fall: Float = 0.09) -> Float {
            let goal = min(1, max(0, target))
            let next = current + (goal - current) * (1 - exp(-dt / (goal > current ? rise : fall)))
            return next < 0.0005 && goal == 0 ? 0 : next
        }
        var bands = field.bands
        for band in 0..<8 { bands[band] = follow(bands[band], drive.bands[band], fall: 0.06) }
        field = AudioSpectrum(
            level: follow(field.level, drive.level), bass: follow(field.bass, drive.bass),
            mid: follow(field.mid, drive.mid), treble: follow(field.treble, drive.treble),
            bands: bands
        )
        average = follow(average, field.level, rise: 0.22, fall: 0.22)
        surge = follow(surge, max(0, field.level - average) * 1.8, rise: 0.015, fall: 0.10)
    }
}
