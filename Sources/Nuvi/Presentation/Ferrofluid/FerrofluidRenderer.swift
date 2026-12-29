import MetalKit
import QuartzCore

/// Steps the ferrofluid and draws it at 60fps. `settings` are
/// live-tunable from the Settings UI. When `simulate` is on (Settings preview), a
/// synthetic voice drives the liquid without a microphone.
final class FerrofluidRenderer: NSObject, MTKViewDelegate {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private var liquidPipeline: MTLRenderPipelineState?
    private var crownPipeline: MTLRenderPipelineState?
    private let startTime = CACurrentMediaTime()

    var level: Float = 0
    var spectrum: AudioSpectrum = .zero
    var settings: FerrofluidSettings = .default
    var simulate: Bool = false

    private var ear = FerrofluidEar()
    private var liquid = FerrofluidLiquid()
    private var crown = FerrofluidCrown()
    private var lastFrameTime: Double = 0

    /// How far the camera leans back over the liquid, in radians.
    static let tilt: Float = 0.35

    /// Mirrors `LiquidUniforms` in the shader.
    struct LiquidUniforms {
        var resolution: SIMD2<Float>
        var drawRadius: Float
        var restField: Float
        var particleCount: Float
        var fluidR: Float
        var fluidG: Float
        var fluidB: Float
        var bgR: Float
        var bgG: Float
        var bgB: Float
    }

    /// Mirrors `CrownUniforms` in the shader.
    struct CrownUniforms {
        var resolution: SIMD2<Float>
        var poolRadius: Float
        var peakCount: Float
        var dropCount: Float
        var sharpness: Float
        var blend: Float
        var tipRadius: Float
        var tilt: Float
        var fluidR: Float
        var fluidG: Float
        var fluidB: Float
        var bgR: Float
        var bgG: Float
        var bgB: Float
    }

    init?(mtkView: MTKView) {
        guard let device = mtkView.device ?? MTLCreateSystemDefaultDevice(),
            let queue = device.makeCommandQueue()
        else {
            return nil
        }
        self.device = device
        self.queue = queue
        super.init()

        mtkView.device = device
        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.framebufferOnly = true
        mtkView.layer?.isOpaque = false
        mtkView.enableSetNeedsDisplay = false
        mtkView.isPaused = false
        mtkView.preferredFramesPerSecond = 60

        do {
            try buildPipeline(view: mtkView)
        } catch {
            NuviLog.write("Nuvi: failed to build ferrofluid pipeline: \(error)")
            return nil
        }
    }

    private func buildPipeline(view: MTKView) throws {
        let library = try device.makeLibrary(source: FerrofluidShaderSource, options: nil)

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "nuvi_vertex")

        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = view.colorPixelFormat
        attachment.isBlendingEnabled = true
        attachment.sourceRGBBlendFactor = .sourceAlpha
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha

        descriptor.fragmentFunction = library.makeFunction(name: "nuvi_liquid")
        liquidPipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        descriptor.fragmentFunction = library.makeFunction(name: "nuvi_crown")
        crownPipeline = try device.makeRenderPipelineState(descriptor: descriptor)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let descriptor = view.currentRenderPassDescriptor,
            let drawable = view.currentDrawable,
            let command = queue.makeCommandBuffer()
        else { return }

        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        guard let encoder = command.makeRenderCommandEncoder(descriptor: descriptor) else { return }

        let now = CACurrentMediaTime()
        let elapsed = lastFrameTime > 0 ? Float(now - lastFrameTime) : 1.0 / 60.0
        lastFrameTime = now
        let voice = drive(at: Float(now - startTime), elapsed: elapsed)
        let resolution = SIMD2(Float(view.drawableSize.width), Float(view.drawableSize.height))
        switch settings.style {
        case .organic:
            liquid.advance(by: elapsed, drive: voice, settings: settings)
            encodeLiquid(encoder, resolution: resolution)
        case .spikes:
            crown.advance(by: elapsed, drive: voice, settings: settings)
            encodeCrown(encoder, resolution: resolution)
        }
        encoder.endEncoding()

        command.present(drawable)
        command.commit()
    }

    private func encodeLiquid(_ encoder: MTLRenderCommandEncoder, resolution: SIMD2<Float>) {
        guard let liquidPipeline else { return }
        var uniforms = LiquidUniforms(
            resolution: resolution,
            drawRadius: FerrofluidLiquid.drawRadius(settings),
            restField: FerrofluidLiquid.restField,
            particleCount: Float(liquid.positions.count),
            fluidR: settings.fluidColor.r,
            fluidG: settings.fluidColor.g,
            fluidB: settings.fluidColor.b,
            bgR: settings.backgroundColor.r,
            bgG: settings.backgroundColor.g,
            bgB: settings.backgroundColor.b
        )
        encoder.setRenderPipelineState(liquidPipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<LiquidUniforms>.stride, index: 0)
        encoder.setFragmentBytes(
            liquid.positions, length: MemoryLayout<SIMD2<Float>>.stride * liquid.positions.count, index: 1
        )
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
    }

    private func encodeCrown(_ encoder: MTLRenderCommandEncoder, resolution: SIMD2<Float>) {
        guard let crownPipeline else { return }
        let surface = FerrofluidCrown.Surface(settings)
        let peaks = crown.peakShapes(settings: settings)
        // Metal rejects an empty buffer, so there is always one unused drop.
        let drops = crown.dropShapes + [.zero]
        var uniforms = CrownUniforms(
            resolution: resolution,
            poolRadius: crown.poolRadius,
            peakCount: Float(peaks.count),
            dropCount: Float(drops.count - 1),
            sharpness: surface.sharpness,
            blend: surface.blend,
            tipRadius: FerrofluidCrown.Surface.tipRadius,
            tilt: Self.tilt,
            fluidR: settings.fluidColor.r,
            fluidG: settings.fluidColor.g,
            fluidB: settings.fluidColor.b,
            bgR: settings.backgroundColor.r,
            bgG: settings.backgroundColor.g,
            bgB: settings.backgroundColor.b
        )

        encoder.setRenderPipelineState(crownPipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<CrownUniforms>.stride, index: 0)
        encoder.setFragmentBytes(peaks, length: MemoryLayout<FerrofluidCrown.PeakShape>.stride * peaks.count, index: 1)
        encoder.setFragmentBytes(drops, length: MemoryLayout<SIMD4<Float>>.stride * drops.count, index: 2)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
    }

    /// What the coil receives: the live spectrum, or a synthetic voice.
    private func drive(at time: Float, elapsed: Float) -> AudioSpectrum {
        let sound = simulate ? Self.syntheticVoice(at: time) : spectrum
        return ear.hear(sound, sensitivity: settings.sensitivity, dt: min(0.1, elapsed))
    }

    /// Syllables inside phrases, so the preview also shows the liquid settling. The
    /// energy glides between bands the way it does from one vowel to the next.
    static func syntheticVoice(at time: Float) -> AudioSpectrum {
        let phrase = 0.5 + 0.5 * tanh(6 * sin(time * 0.9))
        let syllable = pow(max(0, sin(time * 13)), 2) * phrase
        let vowel = 2.2 + 1.6 * sin(time * 2.3) + 0.8 * sin(time * 5.1)
        var bands = SIMD8<Float>.zero
        for band in 0..<8 {
            let distance = Float(band) - vowel
            bands[band] = 0.05 * syllable * exp(-distance * distance / 1.6)
        }
        bands[0] += 0.02 * syllable
        bands[7] += 0.012 * phrase * max(0, sin(time * 13 + 2.6))
        let level = min(1, (bands * bands).sum().squareRoot() * 12)
        return AudioSpectrum(level: level, bass: 0, mid: 0, treble: 0, bands: bands)
    }
}
