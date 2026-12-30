import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import ScreenScribeCore

/// A full-size screenshot written beside a transcript export.
public struct ExportedScreenshot: Sendable, Equatable, Identifiable {
    public var id: UUID { eventID }
    public var figureNumber: Int
    public var eventID: UUID
    public var time: Double
    public var title: String
    /// Base file name without extension, e.g. `00-00-02-Browsing-results`.
    public var fileName: String
    public var url: URL
    public var pixelWidth: Int
    public var pixelHeight: Int
}

public struct ScreenshotExportService: Sendable {
    public init() {}

    /// Converts every archived frame to a full-size JPEG in
    /// `screenshots/<recording>/` and returns the files in transcript order.
    public func export(
        document: TranscriptDocument,
        resourceDirectory: URL?,
        targetDirectory: URL
    ) throws -> (items: [ExportedScreenshot], relativeDirectory: String?) {
        guard let resourceDirectory else { return ([], nil) }
        let index = TranscriptScreenshotIndex.make(document: document)
        guard !index.isEmpty else { return ([], nil) }

        let recordingName = ExportNaming.filesystemStem(
            document.source.filename,
            fallback: "recording"
        )
        let relativeDirectory = "screenshots/\(recordingName)"
        let directory = targetDirectory
            .appendingPathComponent("screenshots", isDirectory: true)
            .appendingPathComponent(recordingName, isDirectory: true)

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw ExportError.writeFailed("The screenshot folder could not be created: \(error.localizedDescription)")
        }

        var items: [ExportedScreenshot] = []
        for screenshot in index {
            let source = resourceDirectory
                .appendingPathComponent("frames", isDirectory: true)
                .appendingPathComponent(screenshot.frameFilename)
            guard FileManager.default.fileExists(atPath: source.path) else { continue }
            let destination = directory.appendingPathComponent("\(screenshot.fileName).jpg")
            let size = try convert(source: source, destination: destination)
            items.append(
                ExportedScreenshot(
                    figureNumber: screenshot.figureNumber,
                    eventID: screenshot.eventID,
                    time: screenshot.time,
                    title: screenshot.title,
                    fileName: screenshot.fileName,
                    url: destination,
                    pixelWidth: size.width,
                    pixelHeight: size.height
                )
            )
        }
        return (items, items.isEmpty ? nil : relativeDirectory)
    }

    private func convert(source: URL, destination: URL) throws -> (width: Int, height: Int) {
        guard let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(
                imageSource,
                0,
                [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
              )
        else {
            throw ExportError.writeFailed("A screenshot could not be read: \(source.lastPathComponent)")
        }
        guard let destinationSource = CGImageDestinationCreateWithURL(
            destination as CFURL,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw ExportError.writeFailed("A screenshot could not be written: \(destination.lastPathComponent)")
        }
        CGImageDestinationAddImage(
            destinationSource,
            image,
            [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary
        )
        guard CGImageDestinationFinalize(destinationSource) else {
            throw ExportError.writeFailed("A screenshot could not be finalized: \(destination.lastPathComponent)")
        }
        return (image.width, image.height)
    }
}
