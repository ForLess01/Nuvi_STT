import Foundation

public struct AudioSpectrum: Sendable, Equatable {
    public var level: Float   // 0...1 overall RMS
    public var bass: Float    // 0...1 (20 - 250 Hz)
    public var mid: Float     // 0...1 (250 - 2500 Hz)
    public var treble: Float  // 0...1 (2500 - 8000 Hz)
    /// Loudness of eight pitch bands from 80 Hz to 8 kHz, low to high. Unlike `level`
    /// it never clips, so loud sounds keep their dynamics.
    public var bands: SIMD8<Float>

    public static let zero = AudioSpectrum(level: 0, bass: 0, mid: 0, treble: 0)

    public init(level: Float, bass: Float, mid: Float, treble: Float, bands: SIMD8<Float> = .zero) {
        self.level = level
        self.bass = bass
        self.mid = mid
        self.treble = treble
        self.bands = bands
    }
}
