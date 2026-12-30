import Foundation

/// One archived screen still, ordered as it appears in the transcript. The
/// figure number matches the `#fig.N` markers produced by the Jefferson
/// exporter so Word and LaTeX writers can place images in the transcript flow.
public struct TranscriptScreenshot: Identifiable, Sendable, Equatable {
    public var id: UUID { eventID }
    public var figureNumber: Int
    public var eventID: UUID
    public var time: Double
    public var title: String
    public var frameFilename: String
    /// Sanitised base name without an extension, e.g. `00-00-02-Browsing-results`.
    public var fileName: String

    public init(
        figureNumber: Int,
        eventID: UUID,
        time: Double,
        title: String,
        frameFilename: String,
        fileName: String
    ) {
        self.figureNumber = figureNumber
        self.eventID = eventID
        self.time = time
        self.title = title
        self.frameFilename = frameFilename
        self.fileName = fileName
    }
}

public enum TranscriptScreenshotIndex {
    public static func make(document: TranscriptDocument) -> [TranscriptScreenshot] {
        let turns = ActivityTurnBuilder.build(from: document)
        var titleByEvent: [UUID: String] = [:]
        for turn in turns {
            for id in turn.screenEventIDs {
                titleByEvent[id] = turn.title
            }
        }

        var seenFrames = Set<String>()
        var usedNames = Set<String>()
        var result: [TranscriptScreenshot] = []
        let events = document.screenEvents
            .filter { $0.frameFilename != nil }
            .sorted { $0.start < $1.start }

        for event in events {
            guard let frameFilename = event.frameFilename,
                  seenFrames.insert(frameFilename).inserted
            else { continue }

            let title = TranscriptText.normalized(titleByEvent[event.id] ?? event.text)
            let shortTitle = title.isEmpty ? "Screenshot" : String(title.prefix(56))
            let clock = Self.fileClock(event.start)
            let base = "\(clock)-\(ExportNaming.filesystemStem(shortTitle))"
            var fileName = base
            var suffix = 2
            while !usedNames.insert(fileName).inserted {
                fileName = "\(base)-\(suffix)"
                suffix += 1
            }
            result.append(
                TranscriptScreenshot(
                    figureNumber: result.count + 1,
                    eventID: event.id,
                    time: event.start,
                    title: title.isEmpty ? "Screenshot" : title,
                    frameFilename: frameFilename,
                    fileName: fileName
                )
            )
        }
        return result
    }

    private static func fileClock(_ seconds: Double) -> String {
        let value = max(0, seconds)
        let hours = Int(value) / 3600
        let minutes = (Int(value) % 3600) / 60
        let wholeSeconds = Int(value) % 60
        return String(format: "%02d-%02d-%02d", hours, minutes, wholeSeconds)
    }
}
