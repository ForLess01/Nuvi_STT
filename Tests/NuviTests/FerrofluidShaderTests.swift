import MetalKit
import XCTest
@testable import Nuvi

final class FerrofluidShaderTests: XCTestCase {
    @MainActor
    func testRendererCompilesTheShaderOnTheGPU() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice(), "Nuvi needs Metal")
        let library = try device.makeLibrary(source: FerrofluidShaderSource, options: nil)
        XCTAssertEqual(Set(library.functionNames), ["nuvi_vertex", "nuvi_liquid", "nuvi_crown"])

        let view = MTKView(frame: NSRect(x: 0, y: 0, width: 36, height: 36), device: device)
        XCTAssertNotNil(FerrofluidRenderer(mtkView: view))
    }

    func testUniformsAreScalarsSoSwiftAndMetalLayoutsMatch() {
        XCTAssertTrue(FerrofluidShaderSource.contains("float2 resolution;"))
        for field in ["fluidR", "fluidG", "fluidB", "bgR", "bgG", "bgB"] {
            XCTAssertTrue(FerrofluidShaderSource.contains("float \(field);"), "Shader missing uniform \(field)")
        }
    }

    func testSettingsCarrySensitivityAndStyle() {
        XCTAssertEqual(FerrofluidSettings.default.sensitivity, 1.0)
        XCTAssertEqual(FerrofluidSettings.default.coreSensitivity, 1.0)
        XCTAssertEqual(FerrofluidSettings.default.dropletSensitivity, 1.0)
        XCTAssertEqual(FerrofluidSettings.default.style, .organic)
        let custom = FerrofluidSettings(
            coreSize: 0.1, reach: 0.5, spikiness: 2, viscosity: 0.03, speed: 1, spikeCount: 6,
            sensitivity: 1.8, coreSensitivity: 1.5, dropletSensitivity: 2.2, style: .spikes
        )
        XCTAssertEqual(custom.sensitivity, 1.8)
        XCTAssertEqual(custom.coreSensitivity, 1.5)
        XCTAssertEqual(custom.dropletSensitivity, 2.2)
        XCTAssertEqual(custom.style, .spikes)
    }

    func testSettingsCarryColorsAndPresets() {
        XCTAssertEqual(FerrofluidSettings.default.backgroundColor, .nuviSoftWhite)
        XCTAssertEqual(FerrofluidSettings.default.fluidColor, .nuviCharcoal)
        XCTAssertFalse(FerrofluidSettings.presets.isEmpty, "Should ship curated presets")
        XCTAssertTrue(FerrofluidSettings.presets.contains { $0.name == "Classic" })

        let approved: Set<[Float]> = [
            [RGBColor.nuviCharcoal.r, RGBColor.nuviCharcoal.g, RGBColor.nuviCharcoal.b],
            [RGBColor.nuviSoftWhite.r, RGBColor.nuviSoftWhite.g, RGBColor.nuviSoftWhite.b],
            [RGBColor.nuviLavender.r, RGBColor.nuviLavender.g, RGBColor.nuviLavender.b]
        ]
        for preset in FerrofluidSettings.presets {
            XCTAssertTrue(
                approved.contains([
                    preset.settings.fluidColor.r,
                    preset.settings.fluidColor.g,
                    preset.settings.fluidColor.b
                ]))
            XCTAssertTrue(
                approved.contains([
                    preset.settings.backgroundColor.r,
                    preset.settings.backgroundColor.g,
                    preset.settings.backgroundColor.b
                ]))
        }
    }
}
