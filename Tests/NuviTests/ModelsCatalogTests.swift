import XCTest
@testable import Nuvi

@MainActor
final class ModelsCatalogTests: XCTestCase {
    func testCatalogParsing() {
        let downloadService = ModelDownloadService(testingCatalog: [])
        downloadService.loadCatalog()

        XCTAssertFalse(downloadService.catalog.isEmpty, "El catálogo de modelos no debería estar vacío")

        // Verificar que contiene el modelo tiny por defecto, mapeado a WhisperKit.
        let tinyModel = downloadService.catalog.first(where: { $0.id == "openai_whisper-tiny" })
        XCTAssertNotNil(tinyModel, "El catálogo debería contener el modelo openai_whisper-tiny")
        XCTAssertEqual(tinyModel?.engine, .whisperKit, "Whisper Tiny debería pertenecer al engine WhisperKit")
        XCTAssertEqual(tinyModel?.icon, "bolt.horizontal.fill", "El icono de Whisper Tiny debería ser bolt.horizontal.fill")

        // Los modelos community placeholder fueron removidos del catálogo.
        XCTAssertNil(downloadService.catalog.first(where: { $0.id == "community_whisper-es-fine" }),
                     "El modelo placeholder community_whisper-es-fine no debería existir")
        XCTAssertNil(downloadService.catalog.first(where: { $0.id == "community_whisper-clinical" }),
                     "El modelo placeholder community_whisper-clinical no debería existir")

        // El catálogo debe ofrecer ambas familias de engine.
        let whisperModels = downloadService.catalog.filter { $0.engine == .whisperKit }
        let parakeetModels = downloadService.catalog.filter { $0.engine == .parakeet }
        XCTAssertFalse(whisperModels.isEmpty, "Debe haber al menos un modelo WhisperKit")
        XCTAssertFalse(parakeetModels.isEmpty, "Debe haber al menos un modelo Parakeet")

        // WhisperKit descarga vía su propia API por nombre de variante (el id),
        // no por URL directa. El id debe ser una variante válida sin espacios.
        for model in whisperModels {
            XCTAssertFalse(model.id.isEmpty, "El modelo WhisperKit debe tener un id de variante")
            XCTAssertFalse(model.id.contains(" "), "El id de variante \(model.id) no debe tener espacios")
        }

        // Parakeet se gestiona vía FluidAudio: sin URL directa, pero con versión declarada.
        for model in parakeetModels {
            XCTAssertNil(model.downloadUrl, "El modelo Parakeet \(model.name) no usa downloadUrl directo")
            XCTAssertNotNil(model.parakeetVersion, "El modelo Parakeet \(model.name) debe declarar parakeetVersion (v2/v3)")
        }
    }

    private func bundledCatalog() -> [AppModel] {
        let service = ModelDownloadService(testingCatalog: [])
        service.loadCatalog()
        return service.catalog
    }

    func testCatalogOffersUltraAndTheRealWhisperTurbo() throws {
        let catalog = bundledCatalog()
        XCTAssertEqual(Set(catalog.map(\.id)).count, catalog.count)
        XCTAssertEqual(catalog.filter(\.recommended).map(\.id), ["parakeet-ultra"])
        let ultra = try XCTUnwrap(catalog.first)
        XCTAssertEqual(ultra.id, "parakeet-ultra", "The recommended model comes first")
        XCTAssertEqual(ultra.parakeetVersion, "ultra")

        // The old entry downloaded the full Large v3 (3.2 GB) under the name of Turbo.
        let old = try XCTUnwrap(catalog.first { $0.id == "openai_whisper-large-v3_turbo" })
        XCTAssertTrue(old.retired)
        let turbo = try XCTUnwrap(catalog.first { $0.id == "openai_whisper-large-v3-v20240930_626MB" })
        XCTAssertFalse(turbo.retired)
        XCTAssertLessThan(turbo.sizeBytes, 700_000_000)

        for model in catalog {
            XCTAssertFalse(model.desc.contains("Japanese") || (model.descEs ?? "").contains("japonés"), model.id)
            XCTAssertFalse((model.descEs ?? "").isEmpty, model.id)
            XCTAssertEqual(ModelStorage.parakeetVersion(modelID: model.id) == model.parakeetVersion, model.engine == .parakeet, model.id)
        }
    }

    func testRetiredModelsShowOnlyToThoseWhoHaveThem() throws {
        let catalog = bundledCatalog()
        let old = "openai_whisper-large-v3_turbo"
        XCTAssertFalse(ModelLibrarySelection.offered(catalog, keeping: []).contains { $0.id == old })
        XCTAssertTrue(ModelLibrarySelection.offered(catalog, keeping: [old]).contains { $0.id == old })
        XCTAssertEqual(ModelLibrarySelection.offered(catalog, keeping: []).count, catalog.filter { !$0.retired }.count)
    }
}
