import Foundation

/// Lossless on-disk representation of a `TranscriptDocument`. The app keeps
/// batch items as lightweight metadata and reloads the JSON only when the
/// analyst opens an item for review.
public enum TranscriptDocumentStore {
    public static func encode(_ document: TranscriptDocument, pretty: Bool = true) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = pretty
            ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            : [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(document)
    }

    public static func decode(_ data: Data) throws -> TranscriptDocument {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(TranscriptDocument.self, from: data)
    }

    public static func read(from url: URL) throws -> TranscriptDocument {
        try decode(Data(contentsOf: url))
    }

    public static func write(_ document: TranscriptDocument, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try encode(document).write(to: url, options: .atomic)
    }
}
