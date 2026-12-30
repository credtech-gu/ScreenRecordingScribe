import Foundation

/// Flattened row used by the app's editable main transcript table.
public struct TranscriptRow: Identifiable, Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case speech = "Speech"
        case screen = "Screen"
    }

    public var id: String
    public var kind: Kind
    public var start: Double
    public var end: Double
    public var speaker: String
    /// Foreground application/service for screen rows. Never a speaker.
    public var context: String?
    public var content: String
    public var verbatimText: String
    public var sourceID: UUID
    public var isEdited: Bool

    public init(
        id: String,
        kind: Kind,
        start: Double,
        end: Double,
        speaker: String,
        context: String? = nil,
        content: String,
        verbatimText: String,
        sourceID: UUID,
        isEdited: Bool
    ) {
        self.id = id
        self.kind = kind
        self.start = start
        self.end = end
        self.speaker = speaker
        self.context = context
        self.content = content
        self.verbatimText = verbatimText
        self.sourceID = sourceID
        self.isEdited = isEdited
    }

    public var timeRange: String {
        "\(start.transcriptClock)–\(end.transcriptClock)"
    }

    public var searchableText: String {
        "\(speaker) \(context ?? "") \(content) \(verbatimText) \(kind.rawValue)"
    }
}

extension TranscriptDocument {
    public var rows: [TranscriptRow] {
        let speakerLabels = Dictionary(uniqueKeysWithValues: speakers.map { ($0.id, $0.label) })
        let speech = utterances.map { utterance in
            TranscriptRow(
                id: "speech-\(utterance.id.uuidString)",
                kind: .speech,
                start: utterance.start,
                end: utterance.end,
                speaker: speakerLabels[utterance.speakerID] ?? utterance.speakerID,
                content: utterance.text,
                verbatimText: "",
                sourceID: utterance.id,
                isEdited: utterance.isEdited
            )
        }
        let screen = screenEvents.map { event in
            TranscriptRow(
                id: "screen-\(event.id.uuidString)",
                kind: .screen,
                start: event.start,
                end: event.end,
                speaker: "",
                context: event.application?.focusLabel ?? "Screen",
                content: event.text,
                verbatimText: event.verbatimText.joined(separator: " | "),
                sourceID: event.id,
                isEdited: event.isEdited
            )
        }
        return (speech + screen).sorted {
            if abs($0.start - $1.start) > 0.001 { return $0.start < $1.start }
            return $0.kind.rawValue < $1.kind.rawValue
        }
    }

    public mutating func applyRowEdit(id: String, content: String, start: Double, end: Double, speaker: String) {
        if let index = utterances.firstIndex(where: { "speech-\($0.id.uuidString)" == id }) {
            utterances[index].text = content
            utterances[index].start = max(0, start)
            utterances[index].end = max(utterances[index].start, end)
            if let matchingSpeaker = speakers.first(where: { $0.label == speaker || $0.id == speaker }) {
                utterances[index].speakerID = matchingSpeaker.id
            } else {
                let label = speaker.trimmingCharacters(in: .whitespacesAndNewlines)
                if !label.isEmpty {
                    let created = Speaker(
                        id: "speaker-custom-\(UUID().uuidString.prefix(8))",
                        label: label,
                        isUserConfirmed: true
                    )
                    speakers.append(created)
                    utterances[index].speakerID = created.id
                }
            }
            utterances[index].isEdited = true
        } else if let index = screenEvents.firstIndex(where: { "screen-\($0.id.uuidString)" == id }) {
            screenEvents[index].text = content
            screenEvents[index].start = max(0, start)
            screenEvents[index].end = max(screenEvents[index].start, end)
            screenEvents[index].isEdited = true
        }
        sortRows()
    }

    public mutating func sortRows() {
        utterances.sort { $0.start < $1.start }
        screenEvents.sort { $0.start < $1.start }
    }
}
