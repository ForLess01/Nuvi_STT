import MetalKit
import QuartzCore

/// Steps the ferrofluid simulation and draws it at 60fps. `settings` are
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

    private var simulation = FerrofluidSimulation()
    private var lastFrameTime: Double = 0

    /// Mirrors `Uniforms` in the shader.
    private struct Uniforms {
        var resolution: SIMD2<Float>
        var time: Float
        var kernelRadius: Float
        var particleCount: Float
        var spikeHeight: Float
        var spikeCount: Float
        var spikiness: Float
        var viscosity: Float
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
        simulation.advance(by: elapsed, drive: drive(at: Float(now - startTime)), settings: settings)

        var uniforms = Uniforms(
            resolution: SIMD2(Float(view.drawableSize.width), Float(view.drawableSize.height)),
            time: simulation.time,
            kernelRadius: FerrofluidSimulation.kernelRadius(settings),
            particleCount: Float(simulation.positions.count),
            spikeHeight: settings.style == .spikes ? simulation.spikeHeight : 0,
            spikeCount: settings.spikeCount,
            spikiness: settings.spikiness,
            viscosity: settings.viscosity,
            fluidR: settings.fluidColor.r,
            fluidG: settings.fluidColor.g,
            fluidB: settings.fluidColor.b,
            bgR: settings.backgroundColor.r,
            bgG: settings.backgroundColor.g,
            bgB: settings.backgroundColor.b
        )

        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.setFragmentBytes(
            simulation.positions,
            length: MemoryLayout<SIMD2<Float>>.stride * simulation.positions.count,
            index: 1
        )
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        encoder.endEncoding()

        command.present(drawable)
        command.commit()
    }

    /// What the coil receives: the live spectrum, or a synthetic voice.
    private func drive(at time: Float) -> AudioSpectrum {
        let gain = max(0.1, settings.sensitivity)
        func scaled(_ value: Float) -> Float { min(1, max(0, value * gain)) }
        if simulate {
            // Syllables inside phrases, so the preview also shows the liquid gathering.
            let phrase = 0.5 + 0.5 * tanh(6 * sin(time * 0.9))
            let syllable = pow(max(0, sin(time * 13)), 2) * phrase
            return AudioSpectrum(
                level: scaled(0.70 * syllable),
                bass: scaled(0.75 * syllable),
                mid: scaled(0.65 * syllable * (0.7 + 0.3 * sin(time * 2.3))),
                treble: scaled(0.50 * phrase * max(0, sin(time * 13 + 2.6)))
            )
        }
        guard spectrum != .zero else {
            return AudioSpectrum(
                level: scaled(level), bass: scaled(level * 0.9),
                mid: scaled(level * 0.7), treble: scaled(level * 0.5)
            )
        }
        return AudioSpectrum(
            level: scaled(level), bass: scaled(spectrum.bass),
            mid: scaled(spectrum.mid), treble: scaled(spectrum.treble)
        )
    }
}
