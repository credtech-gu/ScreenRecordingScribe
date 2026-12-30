import Foundation

/// A diarized speaker turn expressed in seconds. Kept independent of the
/// SpeakerKit types so alignment can be checked without loading models.
public struct DiarizedSpeakerTurn: Codable, Equatable, Sendable {
    public var speakerIndex: Int
    public var start: Double
    public var end: Double

    public init(speakerIndex: Int, start: Double, end: Double) {
        self.speakerIndex = speakerIndex
        self.start = start
        self.end = end
    }
}

/// One recognised word with its word-level timing and the language reported
/// by the decoding window that produced it.
public struct TimedWord: Equatable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double
    public var confidence: Double?
    public var language: String?

    public init(
        text: String,
        start: Double,
        end: Double,
        confidence: Double? = nil,
        language: String? = nil
    ) {
        self.text = text
        self.start = start
        self.end = end
        self.confidence = confidence
        self.language = language
    }
}

/// Assigns diarized speaker turns to Whisper word timings and groups the
/// result into reviewable utterances.
public enum SpeakerAlignment {
    /// Assigns every word to the speaker turn with the greatest temporal
    /// overlap. Words that fall outside every turn go to the nearest turn.
    /// A run of a single word that differs from the speakers on both sides is
    /// folded into its neighbours so diarization flicker does not split a line.
    public static func assignSpeakerIndices(
        words: [TimedWord],
        turns: [DiarizedSpeakerTurn],
        smoothing: Bool = true
    ) -> [Int?] {
        guard !words.isEmpty else { return [] }
        guard !turns.isEmpty else { return Array(repeating: nil, count: words.count) }

        var assignment: [Int?] = words.map { word in
            var best: (index: Int, overlap: Double)?
            for turn in turns {
                let overlap = min(word.end, turn.end) - max(word.start, turn.start)
                if overlap > 0, best == nil || overlap > best!.overlap {
                    best = (turn.speakerIndex, overlap)
                }
            }
            if let best {
                return best.index
            }
            // No overlap: use the closest turn by centre distance.
            let centre = (word.start + word.end) / 2
            var nearest: (index: Int, distance: Double)?
            for turn in turns {
                let turnCentre = (turn.start + turn.end) / 2
                let distance = abs(turnCentre - centre)
                if nearest == nil || distance < nearest!.distance {
                    nearest = (turn.speakerIndex, distance)
                }
            }
            return nearest?.index
        }

        guard smoothing, assignment.count >= 3 else { return assignment }

        func smoothOnce(_ values: [Int?]) -> [Int?] {
            var result = values
            var index = 0
            while index < values.count {
                var end = index
                while end + 1 < values.count, values[end + 1] == values[index] {
                    end += 1
                }
                let runLength = end - index + 1
                if runLength == 1,
                   index > 0,
                   end + 1 < values.count,
                   let previous = values[index - 1],
                   let next = values[end + 1],
                   previous == next,
                   values[index] != previous {
                    result[index] = previous
                }
                index = end + 1
            }
            return result
        }

        assignment = smoothOnce(assignment)
        assignment = smoothOnce(assignment)
        return assignment
    }

    /// Groups consecutive words for the same speaker into utterances. A speaker
    /// change, a pause longer than `maxGap`, or an overlong span starts a new
    /// utterance.
    public static func buildUtterances(
        words: [TimedWord],
        turns: [DiarizedSpeakerTurn],
        speakerID: (Int) -> String = { "speaker-\($0)" },
        maxGap: Double = 0.9,
        maxDuration: Double = 45
    ) -> [Utterance] {
        guard !words.isEmpty else { return [] }
        let indices = assignSpeakerIndices(words: words, turns: turns)

        var utterances: [Utterance] = []
        var currentWords: [TimedWord] = []
        var currentLanguage: String?
        var currentSpeaker: String?

        func flush() {
            guard let first = currentWords.first, let last = currentWords.last else { return }
            let text = TranscriptText.normalized(currentWords.map(\.text).joined())
            guard text.contains(where: { $0.isLetter || $0.isNumber }) else {
                currentWords.removeAll()
                return
            }
            let confidences = currentWords.compactMap(\.confidence)
            let confidence = confidences.isEmpty
                ? nil
                : confidences.reduce(0, +) / Double(confidences.count)
            utterances.append(
                Utterance(
                    start: max(0, first.start),
                    end: max(first.start + 0.01, last.end),
                    speakerID: currentSpeaker ?? Speaker.participant.id,
                    text: text,
                    confidence: confidence,
                    detectedLanguage: currentLanguage
                )
            )
            currentWords.removeAll()
        }

        for (position, word) in words.enumerated() {
            let speaker = indices[position].map(speakerID) ?? Speaker.participant.id
            let gap = currentWords.last.map { word.start - $0.end } ?? 0
            let span = currentWords.first.map { word.end - $0.start } ?? 0
            let changesSpeaker = currentSpeaker != nil && speaker != currentSpeaker
            let isLongPause = !currentWords.isEmpty && gap > maxGap
            let isTooLong = !currentWords.isEmpty && span > maxDuration
            if changesSpeaker || isLongPause || isTooLong {
                flush()
                currentLanguage = nil
            }
            currentSpeaker = speaker
            currentWords.append(word)
            if currentLanguage == nil {
                currentLanguage = word.language
            }
        }
        flush()
        return utterances
    }

    /// Builds stable review speakers from the diarized turns, ordered by the
    /// first time each voice is heard.
    public static func speakers(
        for turns: [DiarizedSpeakerTurn],
        labelPrefix: String = "S"
    ) -> [Speaker] {
        var ordered: [Int] = []
        for turn in turns.sorted(by: { $0.start < $1.start }) {
            if !ordered.contains(turn.speakerIndex) {
                ordered.append(turn.speakerIndex)
            }
        }
        return ordered.enumerated().map { rank, index in
            Speaker(
                id: "speaker-\(index)",
                label: "\(labelPrefix)\(rank + 1)"
            )
        }
    }
}
