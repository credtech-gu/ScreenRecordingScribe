import Foundation

/// InqScribe tab-delimited import records.
///
/// InqScribe expects each line to be a record with two to four fields:
/// start time, end time, speaker, and transcript text. Timecodes use
/// milliseconds, so InqScribe's import frame rate should be set to 1000 fps.
public struct InqScribeExporter: TranscriptFormatting {
    public init() {}

    public func render(document: TranscriptDocument) -> String {
        let labels = Dictionary(uniqueKeysWithValues: document.speakers.map { ($0.id, $0.label) })
        let groups = SpeechGroupingService.group(
            utterances: document.utterances,
            speakerLabels: labels
        )

        var lines: [String] = []
        if !groups.isEmpty {
            for group in groups {
                let speaker = labels[group.speakerID] ?? group.speaker
                let line = record(
                    start: group.start,
                    end: group.end,
                    speaker: speaker,
                    text: group.text
                )
                if !line.isEmpty { lines.append(line) }
            }
        } else {
            // Screen-only recordings still produce usable InqScribe records
            // rather than an empty import.
            for turn in ActivityTurnBuilder.build(from: document) {
                let text = turn.summary.isEmpty ? turn.title : turn.summary
                let line = record(
                    start: turn.start,
                    end: turn.end,
                    speaker: "",
                    text: text
                )
                if !line.isEmpty { lines.append(line) }
            }
        }
        return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }

    private func record(start: Double, end: Double, speaker: String, text: String) -> String {
        let body = field(text)
        guard !body.isEmpty else { return "" }
        return [
            timecode(start),
            timecode(max(start, end)),
            field(speaker),
            body
        ].joined(separator: "\t")
    }

    /// InqScribe forbids tabs and end-of-line characters inside the transcript
    /// field, so the transcript is normalised to one line without tabs.
    private func field(_ value: String) -> String {
        TranscriptText.normalized(value)
            .replacingOccurrences(of: "\t", with: " ")
            .replacingOccurrences(of: "\n", with: "\u{000B}")
    }

    private func timecode(_ seconds: Double) -> String {
        let totalMilliseconds = max(0, Int((seconds * 1_000).rounded()))
        let hours = totalMilliseconds / 3_600_000
        let minutes = (totalMilliseconds % 3_600_000) / 60_000
        let wholeSeconds = (totalMilliseconds % 60_000) / 1_000
        let milliseconds = totalMilliseconds % 1_000
        return String(
            format: "%02d:%02d:%02d.%03d",
            hours,
            minutes,
            wholeSeconds,
            milliseconds
        )
    }
}
