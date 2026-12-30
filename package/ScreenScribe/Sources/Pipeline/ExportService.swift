import AppKit
import Foundation
import UniformTypeIdentifiers
import ScreenScribeCore

enum ExportError: LocalizedError {
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .writeFailed(let reason): "Export failed: \(reason)"
        }
    }
}

public struct ExportService: Sendable {
    public init() {}

    /// Writes one rendering of the document. Existing files are never
    /// overwritten: a numeric suffix is appended (`name-2.jefferson.txt`).
    /// Pass `preferredBaseName` when the caller owns the display name, as the
    /// batch processor does for per-recording folders.
    public func export(
        document: TranscriptDocument,
        format: TranscriptFormat,
        to directory: URL? = nil,
        preferredBaseName: String? = nil,
        resourceDirectory: URL? = nil
    ) throws -> URL {
        let targetDirectory = directory ?? Self.defaultExportDirectory()
        let baseName = preferredBaseName ?? document.source.filename
        do {
            try FileManager.default.createDirectory(at: targetDirectory, withIntermediateDirectories: true)
        } catch {
            throw ExportError.writeFailed(error.localizedDescription)
        }
        if format.isWord {
            let filename = ExportNaming.uniqueFilename(
                baseName: baseName,
                filenameSuffix: format.filenameSuffix,
                fileExtension: format.fileExtension,
                existing: ExportNaming.existingNames(in: targetDirectory)
            )
            let destination = targetDirectory.appendingPathComponent(filename)
            let style: WordTranscriptStyle = format == .jeffersonMondadaWord
                ? .jeffersonMondada
                : .jordanHenderson
            let screenshots = try ScreenshotExportService().export(
                document: document,
                resourceDirectory: resourceDirectory,
                targetDirectory: targetDirectory
            )
            do {
                try WordTranscriptWriter().write(
                    document: document,
                    style: style,
                    screenshots: screenshots.items,
                    resourceDirectory: resourceDirectory,
                    to: destination
                )
            } catch {
                throw ExportError.writeFailed(error.localizedDescription)
            }
            return destination
        }
        if format.isLaTeX {
            let filename = ExportNaming.uniqueFilename(
                baseName: baseName,
                filenameSuffix: format.filenameSuffix,
                fileExtension: format.fileExtension,
                existing: ExportNaming.existingNames(in: targetDirectory)
            )
            let destination = targetDirectory.appendingPathComponent(filename)
            let style: LatexTranscriptStyle = format == .jeffersonMondadaLatex
                ? .jeffersonMondada
                : .jordanHenderson
            let screenshots = try ScreenshotExportService().export(
                document: document,
                resourceDirectory: resourceDirectory,
                targetDirectory: targetDirectory
            )
            do {
                try LatexTranscriptWriter().write(
                    document: document,
                    style: style,
                    screenshots: screenshots.items,
                    figureBasePath: screenshots.relativeDirectory,
                    to: destination
                )
            } catch {
                throw ExportError.writeFailed(error.localizedDescription)
            }
            return destination
        }
        return try export(
            text: TranscriptFormatter.render(document: document, as: format),
            format: format,
            to: targetDirectory,
            preferredBaseName: baseName
        )
    }

    /// Exports to a specific file chosen by the user in an OS save panel.
    /// The caller owns overwrite confirmation; figures are written beside the
    /// chosen file for LaTeX exports.
    public func export(
        document: TranscriptDocument,
        format: TranscriptFormat,
        toFile destination: URL,
        resourceDirectory: URL? = nil
    ) throws -> URL {
        do {
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        } catch {
            throw ExportError.writeFailed(error.localizedDescription)
        }
        if format.isWord {
            let style: WordTranscriptStyle = format == .jeffersonMondadaWord
                ? .jeffersonMondada
                : .jordanHenderson
            let screenshots = try ScreenshotExportService().export(
                document: document,
                resourceDirectory: resourceDirectory,
                targetDirectory: destination.deletingLastPathComponent()
            )
            do {
                try WordTranscriptWriter().write(
                    document: document,
                    style: style,
                    screenshots: screenshots.items,
                    resourceDirectory: resourceDirectory,
                    to: destination
                )
            } catch {
                throw ExportError.writeFailed(error.localizedDescription)
            }
            return destination
        }
        if format.isLaTeX {
            let style: LatexTranscriptStyle = format == .jeffersonMondadaLatex
                ? .jeffersonMondada
                : .jordanHenderson
            let screenshots = try ScreenshotExportService().export(
                document: document,
                resourceDirectory: resourceDirectory,
                targetDirectory: destination.deletingLastPathComponent()
            )
            do {
                try LatexTranscriptWriter().write(
                    document: document,
                    style: style,
                    screenshots: screenshots.items,
                    figureBasePath: screenshots.relativeDirectory,
                    to: destination
                )
            } catch {
                throw ExportError.writeFailed(error.localizedDescription)
            }
            return destination
        }
        let text = TranscriptFormatter.render(document: document, as: format)
        do {
            try text.write(to: destination, atomically: true, encoding: .utf8)
        } catch {
            throw ExportError.writeFailed(error.localizedDescription)
        }
        return destination
    }

    /// Writes already-rendered text with the same collision policy. Used when
    /// the batch processor chooses a different ELAN media reference.
    public func export(
        text: String,
        format: TranscriptFormat,
        to directory: URL? = nil,
        preferredBaseName: String? = nil
    ) throws -> URL {
        if format.isWord || format.isLaTeX {
            throw ExportError.writeFailed("This export requires a parsed transcript document.")
        }
        let targetDirectory = directory ?? Self.defaultExportDirectory()
        do {
            try FileManager.default.createDirectory(at: targetDirectory, withIntermediateDirectories: true)
        } catch {
            throw ExportError.writeFailed(error.localizedDescription)
        }
        let baseName = preferredBaseName ?? "screen-recording"
        let filename = ExportNaming.uniqueFilename(
            baseName: baseName,
            filenameSuffix: format.filenameSuffix,
            fileExtension: format.fileExtension,
            existing: ExportNaming.existingNames(in: targetDirectory)
        )
        let destination = targetDirectory.appendingPathComponent(filename)
        do {
            try text.write(to: destination, atomically: true, encoding: .utf8)
        } catch {
            throw ExportError.writeFailed(error.localizedDescription)
        }
        return destination
    }

    @MainActor
    public func chooseDirectory() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Choose a transcript export folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }

    public static func defaultExportDirectory() -> URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Documents")
        return documents.appendingPathComponent("ScreenRecordingScribe Exports", isDirectory: true)
    }
}
