import MetalKit
import QuartzCore

/// Steps the ferrofluid and draws it at 60fps. `settings` are
/// live-tunable from the Settings UI. When `simulate` is on (Settings preview), a
/// synthetic voice drives the liquid without a microphone.
final class FerrofluidRenderer: NSObject, MTKViewDelegate {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private var pipeline: MTLRenderPipelineState?
    private let startTime = CACurrentMediaTime()

    var level: Float = 0
    var spectrum: AudioSpectrum = .zero
    var settings: FerrofluidSettings = .default
    var simulate: Bool = false

    private var crown = FerrofluidCrown()
    private var lastFrameTime: Double = 0

    /// How far the camera leans back over the liquid, in radians.
    static let tilt: Float = 0.35

    /// Mirrors `Uniforms` in the shader.
    struct Uniforms {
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
              let queue = device.makeCommandQueue() else {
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
            NSLog("Nuvi: failed to build ferrofluid pipeline: \(error)")
            return nil
        }
    }

    private func buildPipeline(view: MTKView) throws {
        let library = try device.makeLibrary(source: FerrofluidShaderSource, options: nil)

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "nuvi_vertex")
        descriptor.fragmentFunction = library.makeFunction(name: "nuvi_fragment")

        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = view.colorPixelFormat
        attachment.isBlendingEnabled = true
        attachment.sourceRGBBlendFactor = .sourceAlpha
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha

        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let pipeline,
              let descriptor = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let command = queue.makeCommandBuffer() else { return }

        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        guard let encoder = command.makeRenderCommandEncoder(descriptor: descriptor) else { return }

        let now = CACurrentMediaTime()
        let elapsed = lastFrameTime > 0 ? Float(now - lastFrameTime) : 1.0 / 60.0
        lastFrameTime = now
        crown.advance(by: elapsed, drive: drive(at: Float(now - startTime)), settings: settings)

        let surface = FerrofluidCrown.Surface(settings)
        let peaks = crown.peakShapes(settings: settings)
        // Metal rejects an empty buffer, so there is always one unused drop.
        let drops = crown.dropShapes + [.zero]
        var uniforms = Uniforms(
            resolution: SIMD2(Float(view.drawableSize.width), Float(view.drawableSize.height)),
            poolRadius: crown.poolRadius,
            peakCount: Float(peaks.count),
            dropCount: Float(drops.count - 1),
            sharpness: surface.sharpness,
            blend: surface.blend,
            tipRadius: surface.tipRadius,
            tilt: Self.tilt,
            fluidR: settings.fluidColor.r,
            fluidG: settings.fluidColor.g,
            fluidB: settings.fluidColor.b,
            bgR: settings.backgroundColor.r,
            bgG: settings.backgroundColor.g,
            bgB: settings.backgroundColor.b
        )

        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.setFragmentBytes(peaks, length: MemoryLayout<FerrofluidCrown.PeakShape>.stride * peaks.count, index: 1)
        encoder.setFragmentBytes(drops, length: MemoryLayout<SIMD4<Float>>.stride * drops.count, index: 2)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        encoder.endEncoding()

        command.present(drawable)
        command.commit()
    }

    /// What the coil receives: the live spectrum, or a synthetic voice.
    private func drive(at time: Float) -> AudioSpectrum {
        guard simulate else {
            return FerrofluidCoil.drive(level: level, spectrum: spectrum, gain: settings.sensitivity)
        }
        // Syllables inside phrases, so the preview also shows the liquid settling.
        // The bands are as weak as in a real voice.
        let phrase = 0.5 + 0.5 * tanh(6 * sin(time * 0.9))
        let syllable = pow(max(0, sin(time * 13)), 2) * phrase
        let voice = AudioSpectrum(
            level: 0.70 * syllable,
            bass: 0.28 * syllable,
            mid: 0.26 * syllable * (0.7 + 0.3 * sin(time * 2.3)),
            treble: 0.08 * phrase * max(0, sin(time * 13 + 2.6))
        )
        return FerrofluidCoil.drive(level: voice.level, spectrum: voice, gain: settings.sensitivity)
    }
}
