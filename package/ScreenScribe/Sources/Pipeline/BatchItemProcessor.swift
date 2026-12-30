import Foundation
import ScreenScribeCore

/// Runs one recording through the existing single-recording pipeline, persists
/// the lossless document, and writes every requested export into a per-item
/// folder. The app's batch coordinator and the command-line verifier share this
/// type so their queue order, persistence, and naming cannot diverge.
public struct BatchItemProcessor: Sendable {
    public struct ExportOutcome: Sendable {
        public var exportedURLs: [URL]
        public var requestedFormats: [TranscriptFormat]
        public var failedFormats: [TranscriptFormat]
        public var warnings: [String]

        public init(
            exportedURLs: [URL],
            requestedFormats: [TranscriptFormat],
            failedFormats: [TranscriptFormat],
            warnings: [String]
        ) {
            self.exportedURLs = exportedURLs
            self.requestedFormats = requestedFormats
            self.failedFormats = failedFormats
            self.warnings = warnings
        }
    }

    public struct Outcome: Sendable {
        public var documentURL: URL
        public var exportDirectory: URL?
        public var exportedURLs: [URL]
        public var duration: Double
        public var contextSummary: String
        public var requestedFormats: [TranscriptFormat]
        public var failedFormats: [TranscriptFormat]
        public var exportWarnings: [String]

        public init(
            documentURL: URL,
            exportDirectory: URL?,
            exportedURLs: [URL],
            duration: Double,
            contextSummary: String,
            requestedFormats: [TranscriptFormat],
            failedFormats: [TranscriptFormat],
            exportWarnings: [String]
        ) {
            self.documentURL = documentURL
            self.exportDirectory = exportDirectory
            self.exportedURLs = exportedURLs
            self.duration = duration
            self.contextSummary = contextSummary
            self.requestedFormats = requestedFormats
            self.failedFormats = failedFormats
            self.exportWarnings = exportWarnings
        }
    }

    private let analyser: TranscriptAnalysisService
    private let exporter: ExportService

    public init(
        analyser: TranscriptAnalysisService = TranscriptAnalysisService(),
        exporter: ExportService = ExportService()
    ) {
        self.analyser = analyser
        self.exporter = exporter
    }

    public func process(
        url: URL,
        baseName: String,
        settings: AnalysisSettings,
        workingDirectory: URL,
        exportRoot: URL?,
        formats: [TranscriptFormat],
        mediaPolicy: ExportMediaPolicy = .linkSource,
        progress: @escaping @Sendable (AnalysisProgress) -> Void
    ) async throws -> Outcome {
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)

        let document = try await analyser.analyse(
            url: url,
            settings: settings,
            workingDirectory: workingDirectory
        ) { update in
            progress(update)
        }
        try Task.checkCancellation()

        let documentURL = workingDirectory.appendingPathComponent("document.json")
        do {
            try TranscriptDocumentStore.write(document, to: documentURL)
        } catch {
            throw AnalysisError.exportFailure("The lossless document could not be saved: \(error.localizedDescription)")
        }

        let requested = BatchFormats.normalized(Set(formats))
        guard let exportRoot, !requested.isEmpty else {
            return Outcome(
                documentURL: documentURL,
                exportDirectory: nil,
                exportedURLs: [],
                duration: document.duration,
                contextSummary: document.applicationContextSummary,
                requestedFormats: requested,
                failedFormats: [],
                exportWarnings: []
            )
        }

        try FileManager.default.createDirectory(at: exportRoot, withIntermediateDirectories: true)
        let folderName = ExportNaming.uniqueDirectoryName(
            baseName: baseName,
            existing: ExportNaming.existingNames(in: exportRoot)
        )
        let itemDirectory = exportRoot.appendingPathComponent(folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: itemDirectory, withIntermediateDirectories: true)

        let exported = try export(
            document: document,
            sourceURL: url,
            baseName: folderName,
            exportDirectory: itemDirectory,
            formats: requested,
            mediaPolicy: mediaPolicy,
            resourceDirectory: workingDirectory
        )

        return Outcome(
            documentURL: documentURL,
            exportDirectory: itemDirectory,
            exportedURLs: exported.exportedURLs,
            duration: document.duration,
            contextSummary: document.applicationContextSummary,
            requestedFormats: exported.requestedFormats,
            failedFormats: exported.failedFormats,
            exportWarnings: exported.warnings
        )
    }

    /// Writes one or more formats into an existing item folder. Export failures
    /// are returned as warnings so analysis work is never discarded because one
    /// format or its media reference failed.
    public func export(
        document: TranscriptDocument,
        sourceURL: URL,
        baseName: String,
        exportDirectory: URL,
        formats: [TranscriptFormat],
        mediaPolicy: ExportMediaPolicy,
        resourceDirectory: URL? = nil
    ) throws -> ExportOutcome {
        try FileManager.default.createDirectory(at: exportDirectory, withIntermediateDirectories: true)
        let requested = BatchFormats.normalized(Set(formats))
        var exported: [URL] = []
        var failed: [TranscriptFormat] = []
        var warnings: [String] = []

        for format in requested {
            try Task.checkCancellation()
            do {
                let output: URL
                if format == .elan, mediaPolicy == .absoluteURL {
                    let text = ELANExporter(mediaReference: .absolute(sourceURL)).render(document: document)
                    output = try exporter.export(
                        text: text,
                        format: format,
                        to: exportDirectory,
                        preferredBaseName: baseName
                    )
                } else {
                    output = try exporter.export(
                        document: document,
                        format: format,
                        to: exportDirectory,
                        preferredBaseName: baseName,
                        resourceDirectory: resourceDirectory
                    )
                }
                exported.append(output)
                if format == .elan {
                    do {
                        try resolveMedia(
                            sourceURL: sourceURL,
                            source: document.source,
                            itemDirectory: exportDirectory,
                            policy: mediaPolicy
                        )
                    } catch {
                        failed.append(.elan)
                        warnings.append(
                            "The EAF was written, but its media reference could not be prepared: \(error.localizedDescription)"
                        )
                    }
                }
            } catch {
                failed.append(format)
                warnings.append("\(format.title) could not be exported: \(error.localizedDescription)")
            }
        }

        return ExportOutcome(
            exportedURLs: exported,
            requestedFormats: requested,
            failedFormats: failed,
            warnings: warnings
        )
    }

    private func resolveMedia(
        sourceURL: URL,
        source: MediaSource,
        itemDirectory: URL,
        policy: ExportMediaPolicy
    ) throws {
        guard policy != .absoluteURL else { return }
        let mediaName = "\(source.filename).\(source.fileExtension)"
        let target = itemDirectory.appendingPathComponent(mediaName)
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: target.path, isDirectory: &isDirectory) {
            if policy == .linkSource,
               let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: target.path) {
                let resolved = URL(fileURLWithPath: destination).resolvingSymlinksInPath()
                if resolved == sourceURL.resolvingSymlinksInPath() { return }
            }
            if policy == .copySource, !isDirectory.boolValue { return }
        }

        switch policy {
        case .linkSource:
            try FileManager.default.createSymbolicLink(at: target, withDestinationURL: sourceURL)
        case .copySource:
            if FileManager.default.fileExists(atPath: target.path) {
                try FileManager.default.removeItem(at: target)
            }
            try FileManager.default.copyItem(at: sourceURL, to: target)
        case .absoluteURL:
            break
        }
    }
}
