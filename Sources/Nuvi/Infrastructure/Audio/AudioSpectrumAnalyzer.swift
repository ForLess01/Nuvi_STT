import Foundation
import Accelerate
import AVFoundation

/// Real-time audio spectrum analyzer using Apple's Accelerate framework (vDSP).
/// Performs a fast 512-point FFT with Hann windowing and extracts perceptual
/// energy across Bass (20-250 Hz), Mid (250-2500 Hz), and Treble (2500-8000 Hz).
/// Ultra-optimized with preallocated single-allocation buffers and SIMD operations.
public final class AudioSpectrumAnalyzer: @unchecked Sendable {
    public static let defaultFFTSize = 512

    private let fftSize: Int
    private let halfSize: Int
    private let log2n: vDSP_Length

    private let window: UnsafeMutablePointer<Float>
    private let inputScratch: UnsafeMutablePointer<Float>
    private let sampleRing: UnsafeMutablePointer<Float>
    private var pendingEnergy: Float = 0
    private var pendingCount = 0
    private let realp: UnsafeMutablePointer<Float>
    private let imagp: UnsafeMutablePointer<Float>
    private let magnitudes: UnsafeMutablePointer<Float>
    private let fftSetup: FFTSetup
    private var split: DSPSplitComplex
    private let lock = NSLock()

    internal static func isSupportedFFTSize(_ size: Int) -> Bool {
        size >= 2 && (size & (size - 1)) == 0
    }

    public init(fftSize: Int = defaultFFTSize) {
        precondition(Self.isSupportedFFTSize(fftSize), "FFT size must be a positive power of two, at least 2")
        self.fftSize = fftSize
        self.halfSize = fftSize / 2
        self.log2n = vDSP_Length(round(log2(Double(fftSize))))

        self.window = .allocate(capacity: fftSize)
        self.inputScratch = .allocate(capacity: fftSize)
        self.sampleRing = .allocate(capacity: fftSize)
        self.sampleRing.initialize(repeating: 0, count: fftSize)
        self.realp = .allocate(capacity: halfSize)
        self.imagp = .allocate(capacity: halfSize)
        self.magnitudes = .allocate(capacity: halfSize)

        vDSP_hann_window(window, vDSP_Length(fftSize), Int32(vDSP_HANN_DENORM))
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            fatalError("Nuvi: Failed to allocate vDSP FFT setup")
        }
        self.fftSetup = setup
        self.split = DSPSplitComplex(realp: realp, imagp: imagp)
    }

    deinit {
        vDSP_destroy_fftsetup(fftSetup)
        window.deallocate()
        inputScratch.deallocate()
        sampleRing.deallocate()
        realp.deallocate()
        imagp.deallocate()
        magnitudes.deallocate()
    }

    /// Analyzes an AVAudioPCMBuffer and returns the resulting spectrum.
    public func analyze(buffer: AVAudioPCMBuffer) -> AudioSpectrum {
        guard let channels = buffer.floatChannelData,
            buffer.frameLength > 0
        else {
            return .zero
        }
        let frames = Int(buffer.frameLength)
        let sampleRate = Float(buffer.format.sampleRate)
        return analyze(samples: channels[0], count: frames, sampleRate: sampleRate)
    }

    /// Analyzes a Swift array of Float samples.
    public func analyze(samples: [Float], sampleRate: Float = 44100.0) -> AudioSpectrum {
        samples.withUnsafeBufferPointer { bufferPtr in
            guard let baseAddress = bufferPtr.baseAddress else { return .zero }
            return analyze(samples: baseAddress, count: bufferPtr.count, sampleRate: sampleRate)
        }
    }

    /// Analyzes raw pointer samples with SIMD vectorization and continuous sliding STFT.
    public func analyze(samples: UnsafePointer<Float>, count: Int, sampleRate: Float) -> AudioSpectrum {
        guard count > 0, sampleRate.isFinite, sampleRate > 0 else { return .zero }
        ingest(samples: samples, count: count)
        return measure(sampleRate: sampleRate)
    }

    /// Takes in audio without measuring it. Every captured sample has to pass through
    /// here, or the start of a syllable can fall between two measurements.
    public func ingest(buffer: AVAudioPCMBuffer) {
        guard let channels = buffer.floatChannelData else { return }
        ingest(samples: channels[0], count: Int(buffer.frameLength))
    }

    private func ingest(samples: UnsafePointer<Float>, count: Int) {
        guard count > 0 else { return }
        lock.lock()
        defer { lock.unlock() }

        // 1. Energy since the last measurement
        var energy: Float = 0
        vDSP_svesq(samples, 1, &energy, vDSP_Length(count))
        pendingEnergy += energy
        pendingCount += count

        // 2. Sliding STFT window: accumulate continuous waveform history
        if count >= fftSize {
            let offset = count - fftSize
            sampleRing.update(from: samples + offset, count: fftSize)
        } else {
            let preserve = fftSize - count
            memmove(sampleRing, sampleRing + count, preserve * MemoryLayout<Float>.stride)
            (sampleRing + preserve).update(from: samples, count: count)
        }
    }

    /// Measures everything taken in since the last call.
    public func measure(sampleRate: Float) -> AudioSpectrum {
        guard sampleRate.isFinite, sampleRate > 0 else { return .zero }
        lock.lock()
        defer { lock.unlock() }

        let rms = pendingCount > 0 ? (pendingEnergy / Float(pendingCount)).squareRoot() : 0
        pendingEnergy = 0
        pendingCount = 0
        guard rms > 0.00001 else {
            vDSP_vclr(sampleRing, 1, vDSP_Length(fftSize))
            return .zero
        }
        let level = min(1.0, max(0.0, rms * 12.0))

        // 3. Apply Hann window over the continuous 512-sample history
        vDSP_vmul(sampleRing, 1, window, 1, inputScratch, 1, vDSP_Length(fftSize))

        // 4. Convert to split complex and execute in-place real-to-complex FFT
        inputScratch.withMemoryRebound(to: DSPComplex.self, capacity: halfSize) { complexPtr in
            vDSP_ctoz(complexPtr, 2, &split, 1, vDSP_Length(halfSize))
        }
        vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(FFT_FORWARD))

        // 5. Compute magnitude spectrum
        vDSP_zvabs(&split, 1, magnitudes, 1, vDSP_Length(halfSize))

        // 5. Frequency band extraction tuned for human speech acoustics
        // Bass: 40 - 280 Hz (male/female fundamental pitch resonance)
        // Mid: 280 - 2800 Hz (vowel formants F1 and F2, core speech power)
        // Treble: 2800 - 8000 Hz (sibilants, fricatives, consonants)
        // Clamp before converting to Int: very small finite sample rates can
        // otherwise overflow the ratio as well as the available FFT bins.
        func bin(_ frequency: Float) -> Int {
            let position = (frequency / sampleRate * Float(fftSize)).rounded()
            guard position.isFinite, position < Float(halfSize) else { return halfSize }
            return max(0, Int(position))
        }
        let kb1 = max(1, bin(40))
        let kb2 = max(kb1, bin(280) - 1)
        let km1 = kb2 + 1
        let km2 = max(km1, bin(2800) - 1)
        let kt1 = km2 + 1
        let kt2 = max(kt1, bin(8000))

        func energy(from start: Int, through end: Int) -> (peak: Float, rms: Float) {
            let last = min(halfSize - 1, end)
            guard start >= 1, start <= last else { return (0, 0) }
            let count = vDSP_Length(last - start + 1)
            var peak: Float = 0
            var rms: Float = 0
            vDSP_maxv(magnitudes + start, 1, &peak, count)
            vDSP_rmsqv(magnitudes + start, 1, &rms, count)
            return (peak, rms)
        }
        let (bassPeak, bassRms) = energy(from: kb1, through: kb2)
        let (midPeak, midRms) = energy(from: km1, through: km2)
        let (treblePeak, trebleRms) = energy(from: kt1, through: kt2)

        // 6. Normalization, peak/RMS blend, and noise floor rejection
        // Full-scale sine magnitude in vDSP_fft_zrip is N/2 = 256.0.
        let normFactor = Float(halfSize)
        let bassRaw = (bassPeak * 0.75 + bassRms * 0.25) / normFactor
        let midRaw = (midPeak * 0.75 + midRms * 0.25) / normFactor
        let trebleRaw = (treblePeak * 0.75 + trebleRms * 0.25) / normFactor

        func cleanBand(_ val: Float) -> Float {
            let threshold: Float = 0.006
            guard val > threshold else { return 0.0 }
            let gated = (val - threshold) / (1.0 - threshold)
            return min(1.0, max(0.0, sqrt(gated * 1.5)))
        }

        let bass = cleanBand(bassRaw)
        let mid = cleanBand(midRaw)
        let treble = cleanBand(trebleRaw)

        // 7. Share the loudness among eight bands, evenly spaced to the ear
        var shares = SIMD8<Float>.zero
        var next = max(1, bin(80))
        for band in 0..<8 {
            let edge = 80 * pow(100, Float(band + 1) / 8)
            let last = max(next, min(halfSize, bin(edge)) - 1)
            guard last < halfSize else { break }
            var power: Float = 0
            vDSP_svesq(magnitudes + next, 1, &power, vDSP_Length(last - next + 1))
            shares[band] = power
            next = last + 1
        }
        let total = shares.sum()
        let bands = total > 0 ? (shares / total).squareRoot() * rms : .zero

        return AudioSpectrum(level: level, bass: bass, mid: mid, treble: treble, bands: bands)
    }
}
