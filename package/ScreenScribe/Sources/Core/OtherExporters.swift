import Foundation

public struct PlainTextExporter: TranscriptFormatting {
    public func render(document: TranscriptDocument) -> String {
        let turns = ActivityTurnBuilder.build(from: document)
        var lines = [document.source.filename, ""]
        for turn in turns {
            lines.append("[\(turn.timeRange)] \(turn.title)")
            if !turn.summary.isEmpty { lines.append(turn.summary) }
            if !turn.speech.isEmpty {
                lines.append("")
                lines.append(turn.speech)
            }
            lines.append("")
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

public struct MarkdownExporter: TranscriptFormatting {
    public func render(document: TranscriptDocument) -> String {
        let turns = ActivityTurnBuilder.build(from: document)
        var lines = [
            "# \(document.source.filename)",
            "",
            "> Activity-first screen-recording transcript generated locally by ScreenRecordingScribe.",
            ""
        ]
        for turn in turns {
            lines.append("## \(turn.title) · \(turn.timeRange)")
            lines.append("")
            if !turn.contexts.isEmpty { lines.append("**Context:** \(TranscriptText.escapeMarkdown(turn.contextLabel))  ") }
            lines.append("\(TranscriptText.escapeMarkdown(turn.summary))")
            if !turn.speech.isEmpty {
                lines.append("")
                lines.append("> \(TranscriptText.escapeMarkdown(turn.speech))")
            }
            if !turn.ocrSummary.isEmpty {
                lines.append("")
                lines.append("**On screen:** " + turn.ocrSummary.map(TranscriptText.quoted).joined(separator: " · "))
            }
            lines.append("")
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

public struct CSVExporter: TranscriptFormatting {
    public func render(document: TranscriptDocument) -> String {
        let turns = ActivityTurnBuilder.build(from: document)
        var rows = ["start_seconds,end_seconds,start_clock,activity,speech,visible_activity"]
        for turn in turns {
            let fields = [
                String(format: "%.3f", turn.start),
                String(format: "%.3f", turn.end),
                turn.start.transcriptClock,
                turn.title,
                turn.speech,
                turn.summary
            ]
            rows.append(fields.map(TranscriptText.csvField).joined(separator: ","))
        }
        return rows.joined(separator: "\n") + "\n"
    }
}

public struct WebVTTExporter: TranscriptFormatting {
    public func render(document: TranscriptDocument) -> String {
        let labels = Dictionary(uniqueKeysWithValues: document.speakers.map { ($0.id, $0.label) })
        let timeline = TranscriptTimeline.items(for: document)
        let utterances = Dictionary(uniqueKeysWithValues: document.utterances.map { ($0.id.uuidString, $0) })
        let events = Dictionary(uniqueKeysWithValues: document.screenEvents.map { ($0.id.uuidString, $0) })

        var cues: [WebVTTCue] = []
        for item in timeline {
            switch item.kind {
            case .speech:
                guard let utterance = utterances[item.id] else { continue }
                let label = labels[utterance.speakerID] ?? utterance.speakerID
                cues.append(WebVTTCue(start: utterance.start, end: utterance.end, text: "<v \(label)>\(TranscriptText.escapeHTML(utterance.text))</v>"))
            case .screen:
                guard let event = events[item.id] else { continue }
                var pieces = ["[SCREEN: \(TranscriptText.escapeHTML(event.text))]"]
                if !event.verbatimText.isEmpty {
                    pieces.append(event.verbatimText.map { "[TEXT: \(TranscriptText.escapeHTML($0))]" }.joined(separator: " "))
                }
                cues.append(WebVTTCue(start: event.start, end: max(event.end, event.start + 0.5), text: pieces.joined(separator: " ")))
            }
        }

        // WebVTT cues must be monotonic. Screen descriptions that overlap a
        // speech cue are folded into that cue rather than reordered.
        var merged: [WebVTTCue] = []
        for cue in cues.sorted(by: { $0.start < $1.start }) {
            if var previous = merged.last,
               cue.start < previous.end,
               previous.text.contains("<v "),
               !cue.text.contains("<v ") {
                previous.end = max(previous.end, cue.end)
                previous.text += " " + cue.text
                merged[merged.count - 1] = previous
            } else {
                merged.append(cue)
            }
        }

        var lines = ["WEBVTT", ""]
        for (index, cue) in merged.enumerated() {
            lines.append("\(index + 1)")
            lines.append("\(Self.timestamp(cue.start)) --> \(Self.timestamp(cue.end))")
            lines.append(cue.text)
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    private struct WebVTTCue {
        var start: Double
        var end: Double
        var text: String
    }

    private static func timestamp(_ seconds: Double) -> String {
        seconds.transcriptClock
    }
}

public struct JSONExporter: TranscriptFormatting {
    public func render(document: TranscriptDocument) -> String {
        do {
            let data = try TranscriptDocumentStore.encode(document)
            return String(decoding: data, as: UTF8.self) + "\n"
        } catch {
            return "{\"error\":\"Could not encode transcript: \(TranscriptText.escapeHTML(error.localizedDescription))\"}\n"
        }
    }
}
