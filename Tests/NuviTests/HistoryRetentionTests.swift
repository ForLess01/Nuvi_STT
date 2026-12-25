import XCTest
@testable import Nuvi

@MainActor
final class HistoryRetentionTests: XCTestCase {
    private var root: URL!
    private var file: URL { root.appendingPathComponent("history.json") }
    private var old: URL { root.appendingPathComponent("old/history.json") }
    private var state: URL { file.appendingPathExtension("state") }
    private var now = Date(timeIntervalSince1970: 1_800_000_000)
    private var retention = HistoryRetention.never
    private var isEnabled = true

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("NuviTests-Retention-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func makeStore(fileManager: FileManager = .default) -> HistoryStore {
        HistoryStore(persistenceURL: file, legacyPersistenceURL: old, isHistoryEnabled: { self.isEnabled },
                     fileManager: fileManager, retention: { self.retention }, now: { self.now })
    }

    private func write(_ entries: [(String, TimeInterval)], to url: URL) throws {
        let entries = entries.map { HistoryEntry(text: $0.0, date: now.addingTimeInterval(-$0.1)) }
        try JSONEncoder().encode(entries).write(to: url)
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    func testNothingIsDeletedUntilTheUserAsks() throws {
        try write([("ancient", 10 * 365 * 86_400)], to: file)
        let store = makeStore()
        XCTAssertFalse(store.deleteIfExpired())
        XCTAssertNil(store.nextDeletion)
        XCTAssertEqual(store.entries.map(\.text), ["ancient"])
    }

    func testEverythingGoesWhenTheOldestReachesThePeriod() throws {
        for (period, seconds) in [(HistoryRetention.hour, 3_600.0), (.day, 86_400), (.week, 7 * 86_400), (.month, 30 * 86_400)] {
            retention = period
            try write([("new", 5), ("old", seconds - 60)], to: file)
            try? FileManager.default.removeItem(at: state)
            let store = makeStore()
            XCTAssertEqual(store.nextDeletion, now.addingTimeInterval(60))
            XCTAssertFalse(store.deleteIfExpired(), "\(period)")
            XCTAssertEqual(store.entries.count, 2)

            now += 60
            XCTAssertTrue(store.deleteIfExpired(), "\(period)")
            XCTAssertTrue(store.entries.isEmpty, "Also the new one")
            XCTAssertFalse(exists(file))
            XCTAssertNil(store.nextDeletion)
            XCTAssertNil(store.lastPersistenceError)
            XCTAssertTrue(makeStore().entries.isEmpty)
        }
    }

    func testWhatExpiredWhileNuviWasClosedIsDeletedAtLaunch() throws {
        retention = .day
        try write([("one", 60), ("two", 2 * 86_400)], to: file)
        try write([("only in the old file", 3 * 86_400)], to: old)
        let store = makeStore()
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertFalse(exists(file))
        XCTAssertFalse(exists(old))
    }

    /// The Trash would keep the text past its period.
    func testWithAPeriodTheOldFileIsNotMovedToTheTrash() throws {
        retention = .week
        try write([("current", 60)], to: file)
        try Data("migrated".utf8).write(to: state)
        try write([("only in the old file", 120)], to: old)
        let manager = NoTrash()
        let store = makeStore(fileManager: manager)
        XCTAssertEqual(store.entries.map(\.text), ["current"])
        XCTAssertFalse(exists(old))
        XCTAssertFalse(manager.wasUsed)
    }

    func testAFileThatCannotBeReadAlsoExpires() throws {
        retention = .hour
        try Data("broken, but with text".utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-600)], ofItemAtPath: file.path)
        let store = makeStore()
        XCTAssertTrue(exists(file))
        now += 3_000
        XCTAssertTrue(store.deleteIfExpired())
        XCTAssertFalse(exists(file))
    }

    func testADictationAfterThePeriodStartsANewOne() throws {
        retention = .hour
        let store = makeStore()
        store.add("first")
        now += 3_600
        store.add("second")
        XCTAssertEqual(store.entries.map(\.text), ["second"])
        XCTAssertEqual(store.nextDeletion, now.addingTimeInterval(3_600))
        store.flushPersistence()
        XCTAssertEqual(makeStore().entries.map(\.text), ["second"])
    }

    func testAClockThatWasAheadDoesNotKeepTheTextForever() throws {
        retention = .day
        try write([("from the future", -5 * 86_400)], to: file)
        XCTAssertTrue(makeStore().entries.isEmpty)
    }

    func testItIsDeletedAloneWhileNuviIsOpen() async throws {
        retention = .hour
        now = Date()
        try write([("text", 3_600 - 0.3)], to: file)
        let store = HistoryStore(persistenceURL: file, isHistoryEnabled: { true }, retention: { self.retention })
        XCTAssertEqual(store.entries.count, 1)
        let deadline = Date().addingTimeInterval(5)
        while !store.entries.isEmpty, Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertFalse(exists(file))
    }

    func testChoosingAPeriodAppliesItAtOnce() throws {
        try write([("old", 7_200)], to: file)
        let store = makeStore()
        XCTAssertTrue(store.wouldDeleteNow(with: .hour))
        XCTAssertFalse(store.wouldDeleteNow(with: .day))
        XCTAssertFalse(store.wouldDeleteNow(with: .never))
        retention = .hour
        store.applyRetention()
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertFalse(exists(file))
    }

    func testAFailedDeletionStaysVisibleAndIsTriedAgain() throws {
        retention = .hour
        try write([("text", 60)], to: file)
        let manager = StubbornFiles()
        let store = makeStore(fileManager: manager)
        now += 3_600
        XCTAssertTrue(store.deleteIfExpired())
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertNotNil(store.lastPersistenceError)
        XCTAssertTrue(exists(file))

        // The file was saved a moment ago. That must not give the text another whole period.
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
        now += 301
        XCTAssertTrue(store.deleteIfExpired())
        XCTAssertTrue(exists(file))
        manager.refuses = false
        XCTAssertTrue(store.deleteIfExpired())
        XCTAssertNil(store.lastPersistenceError)
        XCTAssertFalse(exists(file))
        XCTAssertFalse(store.deleteIfExpired(), "there is nothing left to delete")
    }

    func testRetryReplacesLockedHistoryWithOnlyTheNewDictations() throws {
        retention = .hour
        try write([("expired", 3_600)], to: file)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file.path) }
        let store = makeStore()
        XCTAssertNotNil(store.lastPersistenceError)
        store.add("first new dictation")
        store.flushPersistence()
        XCTAssertEqual(try JSONDecoder().decode([HistoryEntry].self, from: Data(contentsOf: file)).map(\.text), ["expired"])
        now += 250
        store.add("second new dictation")
        store.flushPersistence()
        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file.path)
        now += 51
        store.applyRetention()
        store.flushPersistence()
        XCTAssertEqual(store.nextDeletion, now.addingTimeInterval(3_600 - 301))
        XCTAssertEqual(store.entries.map(\.text), ["second new dictation", "first new dictation"])
        XCTAssertEqual(makeStore().entries, store.entries)
    }

    func testRetryRunsOnItsOwnAfterDictatingWhileLocked() async throws {
        now = Date()
        try write([("expired", 3_601)], to: file)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file.path) }
        let store = HistoryStore(persistenceURL: file, isHistoryEnabled: { true },
                                 retention: { .hour }, retryInterval: 0.2)
        store.add("keep")
        store.flushPersistence()
        XCTAssertNotNil(store.lastPersistenceError)
        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file.path)

        let deadline = Date().addingTimeInterval(5)
        while store.lastPersistenceError != nil, Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNil(store.lastPersistenceError)
        XCTAssertEqual(makeStore().entries.map(\.text), ["keep"])
    }

    func testRetryRemovesLockedLegacyCopyWithoutClearingTheNewHistory() throws {
        retention = .hour
        try write([("expired", 3_600)], to: file)
        try write([("old copy", 4_000)], to: old)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: old.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: old.path) }
        let store = makeStore()
        store.add("keep")
        store.flushPersistence()
        XCTAssertTrue(exists(old))
        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: old.path)
        now += 301
        store.applyRetention()
        store.flushPersistence()
        XCTAssertFalse(exists(old))
        XCTAssertEqual(store.entries.map(\.text), ["keep"])
        XCTAssertEqual(makeStore().entries, store.entries)
    }

    func testAFailedDeletionIsNotForgottenAfterARelaunch() throws {
        retention = .month
        try write([("text", 30 * 86_400)], to: file)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
        let manager = StubbornFiles()
        _ = makeStore(fileManager: manager)
        XCTAssertTrue(exists(file))

        let again = makeStore(fileManager: manager)
        XCTAssertTrue(again.entries.isEmpty)
        XCTAssertNotNil(again.lastPersistenceError, "Settings must not say that all is well")

        manager.refuses = false
        XCTAssertNil(makeStore(fileManager: manager).lastPersistenceError)
        XCTAssertFalse(exists(file))
    }

    func testAFolderThatRefusesEverythingIsAlsoTriedAgain() throws {
        retention = .hour
        try write([("text", 60)], to: file)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
        let store = makeStore()
        now += 3_600
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
        XCTAssertTrue(store.deleteIfExpired())
        XCTAssertTrue(exists(file))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        XCTAssertTrue(store.deleteIfExpired())
        XCTAssertFalse(exists(file))
    }

    func testThePeriodIsSavedAndNeverIsTheDefault() {
        let suite = "NuviTests.retention.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(SettingsStore(defaults: defaults).historyRetention, .never)
        SettingsStore(defaults: defaults).historyRetention = .week
        XCTAssertEqual(SettingsStore(defaults: defaults).historyRetention, .week)
        defaults.set("something else", forKey: "nuvi.historyRetention")
        XCTAssertEqual(SettingsStore(defaults: defaults).historyRetention, .never)
    }
}

private final class NoTrash: FileManager, @unchecked Sendable {
    var wasUsed = false
    override func trashItem(at url: URL, resultingItemURL: AutoreleasingUnsafeMutablePointer<NSURL?>?) throws { wasUsed = true }
}

private final class StubbornFiles: FileManager, @unchecked Sendable {
    var refuses = true
    override func removeItem(at url: URL) throws {
        if refuses { throw CocoaError(.fileWriteNoPermission) }
        try super.removeItem(at: url)
    }
}
