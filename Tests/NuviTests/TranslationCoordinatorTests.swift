import XCTest
@testable import Nuvi

@MainActor
final class TranslationCoordinatorTests: XCTestCase {
    private final class Clock {
        var durations: [UInt64] = []
        var callbacks: [@MainActor @Sendable () -> Void] = []
        var cancelled: [Int] = []
        func schedule(_ duration: UInt64, _ action: @escaping @MainActor @Sendable () -> Void) -> () -> Void {
            let index = callbacks.count
            durations.append(duration)
            callbacks.append(action)
            return { self.cancelled.append(index) }
        }
    }

    private func waitUntil(_ predicate: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<1_000 {
            if predicate() { return }
            await Task.yield()
        }
        XCTFail("Expected asynchronous event", file: file, line: line)
    }

    func testPreparationHasSeparateBudgetThenTranslationDeadlineCancelsNativeOperation() async {
        let clock = Clock()
        let coordinator = TranslationCoordinator(translationTimeout: 5, preparationTimeout: 60,
                                                  scheduleTimeout: clock.schedule)
        let request = Task { try await coordinator.translate("Esta oración está escrita en español.", to: .englishUS) }
        await waitUntil { coordinator.configuration != nil }
        var preparation: CheckedContinuation<Void, Never>?
        var translation: CheckedContinuation<String, Never>?
        var cancellations = 0
        let operation = Task {
            await coordinator.perform(prepare: { await withCheckedContinuation { preparation = $0 } },
                                      translate: { _ in await withCheckedContinuation { translation = $0 } },
                                      cancel: { cancellations += 1 })
        }
        await waitUntil { preparation != nil }
        XCTAssertEqual(clock.durations, [60])
        XCTAssertNil(translation)
        preparation?.resume()
        await waitUntil { translation != nil }
        XCTAssertEqual(clock.durations, [60, 5])
        XCTAssertEqual(clock.cancelled, [0])
        // Even a queued callback from the cancelled preparation deadline must be stale.
        clock.callbacks[0]()
        XCTAssertNotNil(coordinator.configuration)
        clock.callbacks.last?()
        do { _ = try await request.value; XCTFail("Expected timeout") } catch {}
        XCTAssertEqual(cancellations, 1)
        XCTAssertNil(coordinator.configuration)
        translation?.resume(returning: "late result")
        await operation.value
        XCTAssertEqual(cancellations, 1)
    }

    func testUnidentifiableInputRetainsAutomaticCombinedFallback() async throws {
        let clock = Clock()
        let coordinator = TranslationCoordinator(translationTimeout: 5, preparationTimeout: 60,
                                                  scheduleTimeout: clock.schedule)
        XCTAssertNil(TranslationCoordinator.detectedSourceLanguage("12345"))
        let request = Task { try await coordinator.translate("12345", to: .englishUS) }
        await waitUntil { coordinator.configuration != nil }
        XCTAssertNil(coordinator.configuration?.source)
        var preparations = 0
        await coordinator.perform(prepare: { preparations += 1 }, translate: { text in text }, cancel: {})
        let result = try await request.value
        XCTAssertEqual(result, "12345")
        XCTAssertEqual(preparations, 0)
        XCTAssertEqual(clock.durations, [60])
        XCTAssertNil(coordinator.configuration)
    }

    func testCancellationDuringPreparationFinishesCallerAndIgnoresLateCompletion() async {
        let clock = Clock()
        let coordinator = TranslationCoordinator(scheduleTimeout: clock.schedule)
        let request = Task { try await coordinator.translate("Esta oración está escrita en español.", to: .englishUS) }
        await waitUntil { coordinator.configuration != nil }
        var preparation: CheckedContinuation<Void, Never>?
        var translations = 0
        var cancellations = 0
        let operation = Task {
            await coordinator.perform(prepare: { await withCheckedContinuation { preparation = $0 } },
                                      translate: { _ in translations += 1; return "unexpected" },
                                      cancel: { cancellations += 1 })
        }
        await waitUntil { preparation != nil }
        request.cancel()
        do { _ = try await request.value; XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(cancellations, 1)
        preparation?.resume()
        await operation.value
        XCTAssertEqual(translations, 0)
        XCTAssertNil(coordinator.configuration)
    }

    func testOriginalAndSameLanguageBypassAllOperations() async throws {
        let clock = Clock()
        let coordinator = TranslationCoordinator(scheduleTimeout: clock.schedule)
        let original = try await coordinator.translate("Hello", to: .original)
        let english = try await coordinator.translate("This is a complete English sentence.", to: .englishUS)
        XCTAssertEqual(original, "Hello")
        XCTAssertEqual(english, "This is a complete English sentence.")
        XCTAssertTrue(clock.durations.isEmpty)
    }
    func testReplacementRejectsOldCompletionAndInvalidatesSamePairConfiguration() async throws {
        let clock = Clock()
        let coordinator = TranslationCoordinator(scheduleTimeout: clock.schedule)
        let first = Task { try await coordinator.translate("Esta oración está escrita en español.", to: .englishUS) }
        await waitUntil { coordinator.configuration != nil }
        let version = coordinator.configuration?.version
        var late: CheckedContinuation<String, Never>?
        var cancellations = 0
        let operation = Task {
            await coordinator.perform(prepare: {},
                                      translate: { _ in await withCheckedContinuation { late = $0 } },
                                      cancel: { cancellations += 1 })
        }
        await waitUntil { late != nil }
        let second = Task { try await coordinator.translate("Esta otra oración también está en español.", to: .englishUS) }
        await waitUntil { coordinator.configuration?.version != version }
        do { _ = try await first.value; XCTFail("Expected replacement cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(cancellations, 1)
        late?.resume(returning: "old")
        await operation.value
        XCTAssertNotNil(coordinator.configuration)
        await coordinator.perform(prepare: {}, translate: { _ in "new" }, cancel: {})
        let result = try await second.value
        XCTAssertEqual(result, "new")
        XCTAssertNil(coordinator.configuration)
    }

    func testPreparationTimeoutStopsBeforeTranslation() async {
        let clock = Clock()
        let coordinator = TranslationCoordinator(scheduleTimeout: clock.schedule)
        let request = Task { try await coordinator.translate("Esta oración está escrita en español.", to: .englishUS) }
        await waitUntil { coordinator.configuration != nil }
        var preparation: CheckedContinuation<Void, Never>?
        var translated = false
        var cancellations = 0
        let operation = Task {
            await coordinator.perform(prepare: { await withCheckedContinuation { preparation = $0 } },
                                      translate: { _ in translated = true; return "unexpected" },
                                      cancel: { cancellations += 1 })
        }
        await waitUntil { preparation != nil }
        clock.callbacks[0]()
        do { _ = try await request.value; XCTFail("Expected preparation timeout") } catch {}
        XCTAssertEqual(cancellations, 1)
        preparation?.resume()
        await operation.value
        XCTAssertFalse(translated)
        XCTAssertNil(coordinator.configuration)
    }

    func testInstalledPairTranslatesHeadlesslyWithoutPublishingViewConfiguration() async throws {
        let clock = Clock()
        var sessionSource: String?
        var sessionTarget: String?
        let backend = TranslationCoordinator.DirectBackend(
            checkAvailability: { _, _ in .installed },
            makeSession: { source, target in
                sessionSource = source.minimalIdentifier
                sessionTarget = target.minimalIdentifier
                return (
                    translate: { _ in "This sentence is written in Spanish." },
                    cancel: {}
                )
            }
        )
        let coordinator = TranslationCoordinator(
            translationTimeout: 5,
            preparationTimeout: 60,
            scheduleTimeout: clock.schedule,
            directBackend: backend
        )

        let result = try await coordinator.translate("Esta oración está escrita en español.", to: .englishUS)

        XCTAssertEqual(result, "This sentence is written in Spanish.")
        XCTAssertEqual(sessionSource, "es")
        XCTAssertEqual(sessionTarget, "en")
        XCTAssertNil(coordinator.configuration, "Installed pairs must not require view hosting")
        XCTAssertTrue(clock.durations.allSatisfy { $0 == 5 }, "Headless path must use translation timeout, not 60s preparation")
    }

    func testUnsupportedPairFailsFastWithoutWaitingForViewHosting() async {
        let clock = Clock()
        var sessionCreated = false
        let backend = TranslationCoordinator.DirectBackend(
            checkAvailability: { _, _ in .unsupported },
            makeSession: { _, _ in
                sessionCreated = true
                return (translate: { $0 }, cancel: {})
            }
        )
        let coordinator = TranslationCoordinator(
            translationTimeout: 5,
            preparationTimeout: 60,
            scheduleTimeout: clock.schedule,
            directBackend: backend
        )

        do {
            _ = try await coordinator.translate("Esta oración está escrita en español.", to: .englishUS)
            XCTFail("Expected unsupported language pair to fail fast")
        } catch let error as NuviError {
            XCTAssertEqual(error.code, "NUVI-T07")
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertFalse(sessionCreated)
        XCTAssertNil(coordinator.configuration)
    }

    func testSupportedPairFallsBackToViewHostedConfiguration() async throws {
        let clock = Clock()
        let backend = TranslationCoordinator.DirectBackend(
            checkAvailability: { _, _ in .supported },
            makeSession: { _, _ in (translate: { _ in "unexpected" }, cancel: {}) }
        )
        let coordinator = TranslationCoordinator(
            translationTimeout: 5,
            preparationTimeout: 60,
            scheduleTimeout: clock.schedule,
            directBackend: backend
        )

        let request = Task { try await coordinator.translate("Esta oración está escrita en español.", to: .englishUS) }
        await waitUntil { coordinator.configuration != nil }
        XCTAssertEqual(clock.durations.last, 60)

        await coordinator.perform(prepare: {}, translate: { _ in "Translated via host" }, cancel: {})
        let result = try await request.value
        XCTAssertEqual(result, "Translated via host")
        XCTAssertNil(coordinator.configuration)
    }

    func testInstalledPairTimeoutCancelsDirectSession() async {
        let clock = Clock()
        var cancellations = 0
        var translation: CheckedContinuation<String, Never>?
        let backend = TranslationCoordinator.DirectBackend(
            checkAvailability: { _, _ in .installed },
            makeSession: { _, _ in
                return (
                    translate: { _ in await withCheckedContinuation { translation = $0 } },
                    cancel: { cancellations += 1 }
                )
            }
        )
        let coordinator = TranslationCoordinator(
            translationTimeout: 5,
            preparationTimeout: 60,
            scheduleTimeout: clock.schedule,
            directBackend: backend
        )

        let request = Task { try await coordinator.translate("Esta oración está escrita en español.", to: .englishUS) }
        await waitUntil { translation != nil }
        clock.callbacks.last?()

        do {
            _ = try await request.value
            XCTFail("Expected direct translation timeout")
        } catch {}
        XCTAssertEqual(cancellations, 1)
        translation?.resume(returning: "late")
    }
}
