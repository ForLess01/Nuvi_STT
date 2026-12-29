import Foundation
import Combine

private final class HistoryFileManager: @unchecked Sendable {
    let value: FileManager

    init(_ value: FileManager) {
        self.value = value
    }
}

/// One transcription, persisted for the History screen.
public struct HistoryEntry: Identifiable, Codable, Sendable, Hashable {
    public let id: UUID
    public let text: String
    public let date: Date

    public init(id: UUID = UUID(), text: String, date: Date = Date()) {
        self.id = id
        self.text = text
        self.date = date
    }
}

/// How often the whole history is deleted. It happens when its oldest text reaches the period,
/// so nothing is ever kept for longer.
enum HistoryRetention: String, CaseIterable {
    case never, hour, day, week, month

    var seconds: TimeInterval? {
        switch self {
        case .never: return nil
        case .hour: return 3_600
        case .day: return 86_400
        case .week: return 7 * 86_400
        case .month: return 30 * 86_400
        }
    }
}

/// Persists transcription history to JSON in Application Support. Capped so it
/// never grows unbounded.
@MainActor
public final class HistoryStore: ObservableObject {
    public static let shared = HistoryStore(
        persistenceURL: productionPersistenceURL(),
        legacyPersistenceURL: productionLegacyPersistenceURL(),
        isHistoryEnabled: { SettingsStore.shared.saveHistory },
        retention: { SettingsStore.shared.historyRetention }
    )

    @Published public private(set) var entries: [HistoryEntry] = [] {
        didSet { scheduleDeletion() }
    }

    private let maxEntries = 500
    let persistenceURL: URL?
    private let legacyPersistenceURL: URL?
    @Published public private(set) var lastPersistenceError: String?
    private let isHistoryEnabled: () -> Bool
    private let fileManager: HistoryFileManager
    private let retention: () -> HistoryRetention
    private let now: () -> Date
    private let retryInterval: TimeInterval
    private var pendingDeletion: DispatchWorkItem?
    private var retryAt: Date?
    private var legacyDeletionFailed = false
    private var persistenceGeneration = 0
    private var stateURL: URL? { persistenceURL?.appendingPathExtension("state") }
    /// The history was deleted and nothing was saved since.
    private var isCleared: Bool { stateURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) } == "cleared" }
    private let persistenceQueue = DispatchQueue(label: "nuvi.history.persistence", qos: .utility)

    /// A nil URL is deliberately memory-only. Production uses `shared`, while
    /// tests and previews can construct an isolated store without ever touching
    /// the user's Application Support directory.
    init(
        persistenceURL: URL? = nil,
        legacyPersistenceURL: URL? = nil,
        isHistoryEnabled: @escaping () -> Bool = { SettingsStore.shared.saveHistory },
        fileManager: FileManager = .default,
        retention: @escaping () -> HistoryRetention = { .never },
        retryInterval: TimeInterval = 300,
        now: @escaping () -> Date = { Date() }
    ) {
        self.persistenceURL = persistenceURL
        self.legacyPersistenceURL = legacyPersistenceURL
        self.isHistoryEnabled = isHistoryEnabled
        self.fileManager = HistoryFileManager(fileManager)
        self.retention = retention
        self.retryInterval = retryInterval
        self.now = now
        guard isHistoryEnabled() else {
            purgePersistedHistory()
            return
        }
        migrateIfNeeded()
        load()
        applyRetention()
    }

    // MARK: Automatic deletion

    /// The date of the oldest text. A file that cannot be read counts from its last change, and one
    /// that should already be gone is always due.
    private var oldest: Date? {
        if let first = entries.map(\.date).min() { return first }
        let files = [persistenceURL, legacyPersistenceURL].compactMap { $0 }
            .filter { fileManager.value.fileExists(atPath: $0.path) }
        if !files.isEmpty, retryAt != nil || isCleared { return .distantPast }
        return
            files
            .compactMap { try? fileManager.value.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date }
            .min()
    }

    var nextDeletion: Date? {
        guard !entries.isEmpty, let seconds = retention().seconds else { return nil }
        return oldest?.addingTimeInterval(seconds)
    }

    func wouldDeleteNow(with retention: HistoryRetention) -> Bool {
        guard let seconds = retention.seconds, let oldest else { return false }
        // Also after a clock that was ahead: the text would outlive its period.
        return abs(now().timeIntervalSince(oldest)) >= seconds
    }

    /// Deletes everything once the oldest text reaches the period.
    @discardableResult
    func deleteIfExpired() -> Bool {
        guard wouldDeleteNow(with: retention()) else { return false }
        NuviLog.write("Nuvi/history: the period ended, deleting everything")
        purgePersistedHistory()
        return true
    }

    /// At launch, on a period change, and when either deadline arrives.
    func applyRetention() {
        if !deleteIfExpired(), let retryAt, retryAt <= now() {
            if entries.isEmpty {
                purgePersistedHistory()
            } else {
                // Never unlink a primary file that may already contain new dictations.
                // An atomic save replaces the expired text with the current snapshot.
                self.retryAt = now().addingTimeInterval(retryInterval)
                save()
            }
        }
        scheduleDeletion()
    }

    private func recordDeletionResult(_ message: String?, legacyFailed: Bool) {
        legacyDeletionFailed = legacyFailed
        if message == nil {
            retryAt = nil
        } else if (retryAt ?? .distantPast) <= now() {
            retryAt = now().addingTimeInterval(retryInterval)
        }
        report(message)
        scheduleDeletion()
    }

    private func scheduleDeletion() {
        pendingDeletion?.cancel()
        pendingDeletion = nil
        // Adding a dictation must not postpone cleanup, or shorten the new period.
        var deadline = retryAt
        if (!entries.isEmpty || retryAt == nil), let seconds = retention().seconds, let oldest {
            let expiry = oldest.addingTimeInterval(seconds)
            deadline = min(deadline ?? expiry, expiry)
        }
        guard let deadline else { return }
        let wait = max(deadline.timeIntervalSince(now()), 0.1)
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.applyRetention() }
        }
        pendingDeletion = work
        // The wall clock also runs while the Mac sleeps.
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + wait, execute: work)
    }

    private static func productionPersistenceURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let appFolderName = Bundle.main.bundleIdentifier ?? "com.nuvi.app"
        let primaryDir = base.appendingPathComponent(appFolderName, isDirectory: true)
        let primaryFile = primaryDir.appendingPathComponent("history.json")

        return primaryFile
    }

    private static func productionLegacyPersistenceURL() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Nuvi/history.json")
    }

    public func add(_ text: String) {
        // Respect the privacy setting: when history is off, dictated text is
        // never stored (not in memory, not on disk).
        guard isHistoryEnabled() else {
            purgePersistedHistory()
            return
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        deleteIfExpired()
        entries = Array(([HistoryEntry(text: trimmed, date: now())] + entries).prefix(maxEntries))
        save()
    }

    public func delete(_ entry: HistoryEntry) {
        entries.removeAll { $0.id == entry.id }
        save()
    }

    public func clear() {
        purgePersistedHistory()
    }

    /// The sidecar records migration independently of the data file. A cleared
    /// marker also prevents a failed unlink from making old entries visible.
    private func migrateIfNeeded() {
        guard let persistenceURL, let stateURL,
            !fileManager.value.fileExists(atPath: stateURL.path)
        else { return }
        do {
            try fileManager.value.createDirectory(
                at: persistenceURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !fileManager.value.fileExists(atPath: persistenceURL.path),
                let legacyPersistenceURL,
                fileManager.value.fileExists(atPath: legacyPersistenceURL.path)
            {
                let data = try Data(contentsOf: legacyPersistenceURL)
                _ = try JSONDecoder().decode([HistoryEntry].self, from: data)
                try Self.writePrivate(data, to: persistenceURL, manager: fileManager.value)
            }
            try Self.writePrivate(Data("migrated".utf8), to: stateURL, manager: fileManager.value)
        } catch {
            report(error.localizedDescription)
        }
    }

    private func load() {
        guard let persistenceURL else { return }
        if isCleared { return }
        guard fileManager.value.fileExists(atPath: persistenceURL.path) else { return }
        do {
            let data = try Data(contentsOf: persistenceURL)
            entries = Array(try JSONDecoder().decode([HistoryEntry].self, from: data).prefix(maxEntries))
            retireLegacyCopy()
        } catch {
            report(error.localizedDescription)
        }
    }

    /// The old file would keep what the user deletes from now on. Entries that are only there
    /// were deleted or are past the limit, but nobody was asked about them: they go to the Trash.
    private func retireLegacyCopy() {
        guard let legacyPersistenceURL,
            fileManager.value.fileExists(atPath: legacyPersistenceURL.path)
        else { return }
        do {
            let known = Set(entries.map(\.id))
            let old = try? JSONDecoder().decode([HistoryEntry].self, from: Data(contentsOf: legacyPersistenceURL))
            // With a period, the Trash would keep the text for longer than the user wants.
            if retention() != .never || old?.allSatisfy({ known.contains($0.id) }) == true {
                try fileManager.value.removeItem(at: legacyPersistenceURL)
            } else {
                try fileManager.value.trashItem(at: legacyPersistenceURL, resultingItemURL: nil)
            }
            NuviLog.write("Nuvi/history: retired the copy of an older version")
        } catch {
            if retention() == .never {
                report(error.localizedDescription)
            } else {
                recordDeletionResult(error.localizedDescription, legacyFailed: true)
            }
        }
    }

    private nonisolated static func writePrivate(_ data: Data, to url: URL, manager: FileManager) throws {
        try data.write(to: url, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func report(_ message: String?) {
        lastPersistenceError = message
        if let message { NuviLog.write("Nuvi/history: persistence failed: \(message)") }
    }

    private func save() {
        guard isHistoryEnabled() else { purgePersistedHistory(); return }
        guard let persistenceURL, let stateURL else { return }
        let snapshot = entries
        let fileManager = fileManager
        let retrying = retryAt != nil
        let leftover = legacyDeletionFailed ? legacyPersistenceURL : nil
        persistenceGeneration += 1
        let generation = persistenceGeneration
        persistenceQueue.async { [weak self] in
            var failures: [String] = []
            var legacyFailed = false
            if let leftover, leftover != persistenceURL, fileManager.value.fileExists(atPath: leftover.path) {
                do { try fileManager.value.removeItem(at: leftover) } catch {
                    legacyFailed = true
                    failures.append(error.localizedDescription)
                }
            }
            do {
                try fileManager.value.createDirectory(
                    at: persistenceURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Self.writePrivate(try JSONEncoder().encode(snapshot), to: persistenceURL, manager: fileManager.value)
                try Self.writePrivate(Data("migrated".utf8), to: stateURL, manager: fileManager.value)
            } catch { failures.append(error.localizedDescription) }
            let message = failures.isEmpty ? nil : failures.joined(separator: "; ")
            Task { @MainActor [weak self] in
                guard let self, self.persistenceGeneration == generation else { return }
                if retrying {
                    self.recordDeletionResult(message, legacyFailed: legacyFailed)
                } else {
                    self.report(message)
                }
            }
        }
    }

    private func purgePersistedHistory() {
        entries.removeAll()
        persistenceGeneration += 1
        guard let persistenceURL, let stateURL else { return }
        let fileManager = fileManager
        let legacy = legacyPersistenceURL
        let urls = Set([persistenceURL, legacy].compactMap { $0 })
        var legacyFailed = false
        let failures: [String] = persistenceQueue.sync {
            var failures: [String] = []
            do {
                try fileManager.value.createDirectory(
                    at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Self.writePrivate(Data("cleared".utf8), to: stateURL, manager: fileManager.value)
            } catch { failures.append(error.localizedDescription) }
            for url in urls where fileManager.value.fileExists(atPath: url.path) {
                do { try fileManager.value.removeItem(at: url) } catch {
                    if url == legacy { legacyFailed = true }
                    failures.append(error.localizedDescription)
                }
            }
            return failures
        }
        recordDeletionResult(failures.isEmpty ? nil : failures.joined(separator: "; "), legacyFailed: legacyFailed)
    }

    /// Waits for the last save, before quitting.
    func flushPersistence() {
        persistenceQueue.sync {}
    }
}
