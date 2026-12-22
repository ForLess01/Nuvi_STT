import simd

/// Turns captured sound into a drive for the coils.
///
/// Like an ear, it adapts: loudness is judged against the last few seconds, so a
/// whisper, a shout and a song all use the full range of the liquid. Each band is
/// compared with its own recent past, so what moves the liquid is what changes in the
/// sound: a syllable, another vowel, a drum.
struct FerrofluidEar {
    private var loudest: Float = 0
    private var bandPeak = SIMD8<Float>.zero
    private var bandAverage = SIMD8<Float>.zero

    private enum Tuning {
        /// Sounds this quiet barely move the liquid, however quiet the room is.
        static let quiet: Float = 0.010
        static let floor: Float = 0.0012
        /// How long loud moments are remembered, in seconds.
        static let memory: Float = 2.5
        /// Part of a steady sound that the ear gets used to.
        static let habituation: Float = 0.5
    }

    /// `sensitivity` is the Settings slider. Returns every channel in 0...1.
    mutating func hear(_ sound: AudioSpectrum, sensitivity: Float, dt: Float) -> AudioSpectrum {
        let heard = simd_max(sound.bands - Tuning.floor, .zero)
        let loudness = (heard * heard).sum().squareRoot()
        let quiet = Tuning.quiet / max(0.2, sensitivity).squareRoot()

        let forget = exp(-dt / Tuning.memory)
        loudest = max(loudness, loudest * forget)
        bandPeak = simd_max(heard, bandPeak * forget)
        bandAverage += (heard - bandAverage) * (1 - exp(-dt / 0.6))
        guard loudness > 0 else { return .zero }

        let level = shaped(loudness / max(loudest, quiet), sensitivity)
        // Weak bands, such as the hiss of an "s", count against their own peak, but
        // never so much that noise in an empty band looks like sound.
        let reference = simd_max(bandPeak, SIMD8(repeating: max(loudest * 0.2, quiet * 0.5)))
        let used = bandAverage * Tuning.habituation
        var bands = simd_max(heard - used, .zero) / reference
        for band in 0..<8 { bands[band] = shaped(bands[band], sensitivity) }
        return AudioSpectrum(
            level: level,
            bass: max(bands[0], bands[1]),
            mid: max(bands[2], max(bands[3], bands[4])),
            treble: max(bands[5], max(bands[6], bands[7])),
            bands: bands
        )
    }

    /// Keeps the contrast between loud and soft; sensitivity lifts the soft part.
    private func shaped(_ value: Float, _ sensitivity: Float) -> Float {
        pow(min(1, max(0, value)), 1.5 / max(0.2, sensitivity).squareRoot())
    }
}
