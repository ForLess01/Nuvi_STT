import Foundation

/// The electromagnet under the liquid, fed by the voice.
struct FerrofluidCoil {
    /// Coil current per band, 0...1.
    private(set) var field = AudioSpectrum.zero
    /// How abruptly the voice is rising, 0...1: the start of a syllable.
    private(set) var surge: Float = 0

    private var average: Float = 0

    /// Turns raw band energy into a drive for the coil. It saturates softly, so a high
    /// sensitivity stays expressive instead of sticking at the maximum. The upper bands
    /// of a voice are far weaker than its overall level and get lifted to match.
    static func drive(level: Float, spectrum: AudioSpectrum, gain: Float) -> AudioSpectrum {
        func shaped(_ value: Float, _ lift: Float) -> Float { 1 - exp(-max(0, value) * lift * max(0.1, gain)) }
        guard spectrum != .zero else {
            let value = shaped(level, 0.85)
            return AudioSpectrum(level: value, bass: value * 0.9, mid: value * 0.8, treble: value * 0.5)
        }
        return AudioSpectrum(
            level: shaped(level, 0.85), bass: shaped(spectrum.bass, 2.2),
            mid: shaped(spectrum.mid, 2.2), treble: shaped(spectrum.treble, 5)
        )
    }

    /// A coil resists changes in current: quick to charge, slower to let go.
    mutating func update(_ drive: AudioSpectrum, dt: Float) {
        func follow(_ current: Float, _ target: Float, rise: Float = 0.022, fall: Float = 0.09) -> Float {
            let goal = min(1, max(0, target))
            let next = current + (goal - current) * (1 - exp(-dt / (goal > current ? rise : fall)))
            return next < 0.0005 && goal == 0 ? 0 : next
        }
        field = AudioSpectrum(
            level: follow(field.level, drive.level), bass: follow(field.bass, drive.bass),
            mid: follow(field.mid, drive.mid), treble: follow(field.treble, drive.treble)
        )
        average = follow(average, field.level, rise: 0.22, fall: 0.22)
        surge = follow(surge, max(0, field.level - average) * 1.8, rise: 0.015, fall: 0.10)
    }
}
