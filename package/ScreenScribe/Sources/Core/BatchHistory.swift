import Foundation

/// Lightweight history of batches the analyst has run. Recording names are not
/// stored; entries identify the batch folder and its aggregate counts.
public struct BatchHistoryEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var batchDirectory: URL
    public var exportRoot: URL
    public var name: String
    public var createdAt: Date
    public var updatedAt: Date
    public var total: Int
    public var completed: Int
    public var failed: Int
    public var cancelled: Int
    public var queued: Int
    public var mediaPolicy: ExportMediaPolicy

    public init(
        id: UUID = UUID(),
        batchDirectory: URL,
        exportRoot: URL,
        name: String,
        createdAt: Date,
        updatedAt: Date,
        total: Int,
        completed: Int,
        failed: Int,
        cancelled: Int,
        queued: Int,
        mediaPolicy: ExportMediaPolicy
    ) {
        self.id = id
        self.batchDirectory = batchDirectory
        self.exportRoot = exportRoot
        self.name = name
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.total = total
        self.completed = completed
        self.failed = failed
        self.cancelled = cancelled
        self.queued = queued
        self.mediaPolicy = mediaPolicy
    }
}

public struct BatchHistory: Codable, Equatable, Sendable {
    public var entries: [BatchHistoryEntry]

    public init(entries: [BatchHistoryEntry] = []) {
        self.entries = entries
    }
}

public enum BatchHistoryStore {
    public static func defaultURL() -> URL {
        BatchStateStore.lastStateURL()
            .deletingLastPathComponent()
            .appendingPathComponent("history.json")
    }

    public static func read() -> BatchHistory {
        let url = defaultURL()
        guard FileManager.default.fileExists(atPath: url.path) else {
            return BatchHistory()
        }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(BatchHistory.self, from: Data(contentsOf: url))
        } catch {
            return BatchHistory()
        }
    }

    @discardableResult
    public static func record(_ state: BatchState) -> BatchHistory {
        var history = read()
        let path = state.batchDirectory.standardizedFileURL.path
        let existing = history.entries.first { $0.batchDirectory.standardizedFileURL.path == path }
        let summary = state.queue.summary
        let entry = BatchHistoryEntry(
            id: existing?.id ?? UUID(),
            batchDirectory: state.batchDirectory,
            exportRoot: state.exportRoot,
            name: state.batchDirectory.lastPathComponent,
            createdAt: existing?.createdAt ?? state.savedAt,
            updatedAt: state.savedAt,
            total: summary.total,
            completed: summary.completed,
            failed: summary.failed,
            cancelled: summary.cancelled,
            queued: summary.queued,
            mediaPolicy: state.mediaPolicy
        )
        history.entries.removeAll { $0.batchDirectory.standardizedFileURL.path == path }
        history.entries.insert(entry, at: 0)
        history.entries = Array(history.entries.prefix(30))
        write(history)
        return history
    }

    public static func remove(batchDirectory: URL) {
        var history = read()
        let path = batchDirectory.standardizedFileURL.path
        history.entries.removeAll { $0.batchDirectory.standardizedFileURL.path == path }
        write(history)
    }

    public static func clear() {
        try? FileManager.default.removeItem(at: defaultURL())
    }

    private static func write(_ history: BatchHistory) {
        let url = defaultURL()
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(history).write(to: url, options: .atomic)
        } catch {
            // History is convenience metadata; a failed write must not affect a batch.
        }
    }
}
