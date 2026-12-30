import Foundation

/// How batch EAF exports resolve their source media.
public enum ExportMediaPolicy: String, Codable, CaseIterable, Sendable {
    /// Symlink the source beside the EAF. Default; no large copies.
    case linkSource
    /// Copy the source beside the EAF. Portable but disk-heavy.
    case copySource
    /// Write an absolute file URL into the EAF and leave the source in place.
    case absoluteURL

    public var title: String {
        switch self {
        case .linkSource: "Shortcut beside ELAN file"
        case .copySource: "Copy recording into export"
        case .absoluteURL: "Full path to original recording"
        }
    }

    public var explanation: String {
        switch self {
        case .linkSource:
            "Create a shortcut beside the ELAN file. Smallest option; the original recording must stay where it is."
        case .copySource:
            "Copy the recording into the export folder. Makes the export portable, but uses disk space."
        case .absoluteURL:
            "Write the original recording's full path into the ELAN file. No extra files; the path breaks if the export moves to another Mac."
        }
    }
}

/// Persisted queue metadata so a batch can be resumed after relaunch.
public struct BatchState: Codable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var batchDirectory: URL
    public var workingRoot: URL
    public var exportRoot: URL
    public var settings: AnalysisSettings
    public var formats: [TranscriptFormat]
    public var mediaPolicy: ExportMediaPolicy
    public var queue: BatchQueue
    public var savedAt: Date

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        batchDirectory: URL,
        workingRoot: URL,
        exportRoot: URL,
        settings: AnalysisSettings,
        formats: [TranscriptFormat],
        mediaPolicy: ExportMediaPolicy,
        queue: BatchQueue,
        savedAt: Date = .now
    ) {
        self.schemaVersion = schemaVersion
        self.batchDirectory = batchDirectory
        self.workingRoot = workingRoot
        self.exportRoot = exportRoot
        self.settings = settings
        self.formats = formats
        self.mediaPolicy = mediaPolicy
        self.queue = queue
        self.savedAt = savedAt
    }
}

public enum BatchStateStore {
    public static func lastStateURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base
            .appendingPathComponent("ScreenScribe/BatchState", isDirectory: true)
            .appendingPathComponent("last-batch.json")
    }

    public static func readLast() throws -> BatchState? {
        let url = lastStateURL()
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try read(from: url)
    }

    public static func writeLast(_ state: BatchState) throws {
        try write(state, to: lastStateURL())
    }

    public static func clearLast() {
        try? FileManager.default.removeItem(at: lastStateURL())
    }

    public static func write(_ state: BatchState, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(fractionalFormatter().string(from: date))
        }
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(state).write(to: url, options: .atomic)
    }

    public static func read(from url: URL) throws -> BatchState {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            if let date = fractionalFormatter().date(from: value) { return date }
            if let date = plainFormatter().date(from: value) { return date }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO-8601 date: \(value)"
            )
        }
        return try decoder.decode(BatchState.self, from: Data(contentsOf: url))
    }

    private static func fractionalFormatter() -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }

    private static func plainFormatter() -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }
}
