import Foundation

/// A readable, evidence-backed unit of activity. Raw utterances and screen
/// events remain the source of truth; this model groups them into the phase a
/// person would recognise when reviewing the recording.
public struct TranscriptActivityTurn: Identifiable, Equatable, Sendable {
    public enum ActivityKind: String, Codable, Sendable {
        case application
        case navigation
        case searchResults
        case detailView
        case composition
        case assistantResponse
        case documentEditing
        case scrolling
        case visualChange
        case idle
        case activity

        public var title: String {
            switch self {
            case .application: "Application switch"
            case .navigation: "Navigation"
            case .searchResults: "Search results"
            case .detailView: "Inspecting content"
            case .composition: "Composing text"
            case .assistantResponse: "Assistant response"
            case .documentEditing: "Editing document"
            case .scrolling: "Browsing content"
            case .visualChange: "Visual change"
            case .idle: "Idle screen"
            case .activity: "Activity"
            }
        }
    }

    public var id: String
    public var start: Double
    public var end: Double
    public var kind: ActivityKind
    public var title: String
    public var summary: String
    public var contexts: [String]
    public var speakers: [String]
    public var speech: String
    public var speechRowIDs: [String]
    public var screenEventIDs: [UUID]
    public var evidenceRowIDs: [String]
    public var ocrSummary: [String]
    public var sourceCount: Int
    public var confidence: Double

    public var timeRange: String {
        "\(start.transcriptClock)–\(end.transcriptClock)"
    }

    public var speakerLabel: String {
        speakers.isEmpty ? "—" : speakers.joined(separator: " / ")
    }

    public var contextLabel: String {
        contexts.isEmpty ? "—" : contexts.joined(separator: " · ")
    }

    public var searchableText: String {
        [title, summary, speech, contexts.joined(separator: " "), ocrSummary.joined(separator: " "), kind.rawValue]
            .joined(separator: " ")
    }
}

/// Groups short recognizer fragments for presentation while preserving every
/// original utterance ID and timestamp.
public struct GroupedSpeechSpan: Identifiable, Equatable, Sendable {
    public var id: String
    public var start: Double
    public var end: Double
    public var speaker: String
    public var speakerID: String
    public var text: String
    public var utteranceIDs: [String]
    public var confidence: Double?

    public init(
        id: String,
        start: Double,
        end: Double,
        speaker: String,
        speakerID: String,
        text: String,
        utteranceIDs: [String],
        confidence: Double?
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.speaker = speaker
        self.speakerID = speakerID
        self.text = text
        self.utteranceIDs = utteranceIDs
        self.confidence = confidence
    }
}

public enum SpeechGroupingService {
    public static func group(
        utterances: [Utterance],
        speakerLabels: [String: String],
        maximumGap: Double = 0.9,
        maximumSpan: Double = 12
    ) -> [GroupedSpeechSpan] {
        let sorted = utterances.sorted { $0.start < $1.start }
        var groups: [[Utterance]] = []
        for utterance in sorted {
            guard !TranscriptText.normalized(utterance.text).isEmpty else { continue }
            if var last = groups.last,
               let previous = last.last,
               previous.speakerID == utterance.speakerID,
               utterance.start - previous.end <= maximumGap,
               utterance.end - (last.first?.start ?? utterance.start) <= maximumSpan {
                last.append(utterance)
                groups[groups.count - 1] = last
            } else {
                groups.append([utterance])
            }
        }
        return groups.compactMap { group in
            guard let first = group.first, let last = group.last else { return nil }
            let text = group.map { TranscriptText.normalized($0.text) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            guard !text.isEmpty else { return nil }
            let confidenceValues = group.compactMap(\.confidence)
            let confidence = confidenceValues.isEmpty ? nil : confidenceValues.reduce(0, +) / Double(confidenceValues.count)
            return GroupedSpeechSpan(
                id: "speech-group-\(group.first?.id.uuidString ?? UUID().uuidString)",
                start: first.start,
                end: max(last.end, first.start + 0.01),
                speaker: speakerLabels[first.speakerID] ?? first.speakerID,
                speakerID: first.speakerID,
                text: text,
                utteranceIDs: group.map { $0.id.uuidString },
                confidence: confidence
            )
        }
    }
}

/// Builds activity-first turns. Screen state and visible transitions own the
/// boundaries; speech is attached to the activity that contains it.
public enum ActivityTurnBuilder {
    public static func build(
        from document: TranscriptDocument,
        maximumTurnDuration: Double = 36
    ) -> [TranscriptActivityTurn] {
        let labels = Dictionary(uniqueKeysWithValues: document.speakers.map { ($0.id, $0.label) })
        let groups = SpeechGroupingService.group(utterances: document.utterances, speakerLabels: labels)
        let events = document.screenEvents.sorted { $0.start < $1.start }
        guard !events.isEmpty else {
            return speechOnlyTurns(groups, duration: document.duration)
        }

        var turns: [TranscriptActivityTurn] = []
        var current: ActivityAccumulator?

        func flush() {
            if let current, let turn = current.finish() {
                turns.append(turn)
            }
            current = nil
        }

        for event in events {
            let eventEnd = max(event.end, event.start + 0.01)
            let kind = classify(
                event: event,
                previous: current?.lastEvent,
                previousKind: current?.lastKind,
                document: document
            )
            if let accumulator = current, shouldSplit(accumulator, event: event, kind: kind, maximumTurnDuration: maximumTurnDuration) {
                flush()
            }
            if current == nil {
                current = ActivityAccumulator(event: event, kind: kind)
            } else {
                current?.add(event: event, kind: kind, end: eventEnd)
            }
        }
        flush()

        // Attach each grouped speech span to the activity with the strongest
        // time overlap, or to the nearest activity within a short gap. Speech
        // must not create a parallel speech-first turn when a visible activity
        // is already present.
        var assignedGroups = Set<String>()
        for group in groups {
            var bestIndex: Int?
            var bestScore = -Double.infinity
            for index in turns.indices {
                let turn = turns[index]
                let overlap = min(group.end, turn.end) - max(group.start, turn.start)
                let gap = max(0, max(turn.start - group.end, group.start - turn.end))
                let score: Double
                if overlap > 0 {
                    score = 100 + overlap
                } else if gap <= 5 {
                    score = 50 - gap
                } else {
                    continue
                }
                if score > bestScore {
                    bestScore = score
                    bestIndex = index
                }
            }
            guard let index = bestIndex else { continue }
            assignedGroups.insert(group.id)
            let existing = turns[index].speech
            let text = group.text
            turns[index].speech = existing.isEmpty ? text : "\(existing) \(text)"
            turns[index].speechRowIDs.append(contentsOf: group.utteranceIDs.map { "speech-\($0)" })
            turns[index].speakers = unique(turns[index].speakers + [group.speaker])
            turns[index].start = min(turns[index].start, group.start)
            turns[index].end = max(turns[index].end, group.end)
        }

        let orphans = groups.filter { !assignedGroups.contains($0.id) }
        return (turns + orphanTurns(orphans)).sorted { $0.start < $1.start }
    }

    private static func speechOnlyTurns(_ groups: [GroupedSpeechSpan], duration: Double) -> [TranscriptActivityTurn] {
        groups.map { group in
            TranscriptActivityTurn(
                id: "activity-\(group.id)",
                start: group.start,
                end: group.end,
                kind: .activity,
                title: "Spoken activity",
                summary: "Speech with no visual events available.",
                contexts: [],
                speakers: [group.speaker],
                speech: group.text,
                speechRowIDs: group.utteranceIDs.map { "speech-\($0)" },
                screenEventIDs: [],
                evidenceRowIDs: group.utteranceIDs.map { "speech-\($0)" },
                ocrSummary: [],
                sourceCount: group.utteranceIDs.count,
                confidence: group.confidence ?? 0.5
            )
        }
    }

    private static func orphanTurns(_ groups: [GroupedSpeechSpan]) -> [TranscriptActivityTurn] {
        groups.map { group in
            TranscriptActivityTurn(
                id: "activity-\(group.id)",
                start: group.start,
                end: group.end,
                kind: .activity,
                title: "Spoken activity",
                summary: group.text,
                contexts: [],
                speakers: [group.speaker],
                speech: group.text,
                speechRowIDs: group.utteranceIDs.map { "speech-\($0)" },
                screenEventIDs: [],
                evidenceRowIDs: group.utteranceIDs.map { "speech-\($0)" },
                ocrSummary: [],
                sourceCount: group.utteranceIDs.count,
                confidence: group.confidence ?? 0.5
            )
        }
    }

    private static func shouldSplit(
        _ current: ActivityAccumulator,
        event: ScreenEvent,
        kind: TranscriptActivityTurn.ActivityKind,
        maximumTurnDuration: Double
    ) -> Bool {
        if event.start - current.start > maximumTurnDuration { return true }
        if event.start - current.end >= 4 { return true }
        if let last = current.lastEvent,
           ApplicationContextAnalyzer.identityKey(for: last.application) !=
             ApplicationContextAnalyzer.identityKey(for: event.application) {
            return true
        }
        if kind == current.lastKind { return false }
        if current.lastKind == .application || kind == .application { return true }
        if current.lastKind == .composition || kind == .composition { return true }
        if current.lastKind == .assistantResponse || kind == .assistantResponse { return true }
        if [.searchResults, .detailView, .navigation, .documentEditing].contains(current.lastKind) ||
           [.searchResults, .detailView, .navigation, .documentEditing].contains(kind) {
            return true
        }
        return false
    }

    private static func classify(
        event: ScreenEvent,
        previous: ScreenEvent?,
        previousKind: TranscriptActivityTurn.ActivityKind?,
        document: TranscriptDocument
    ) -> TranscriptActivityTurn.ActivityKind {
        if event.kind == .applicationFocus { return .application }

        let evidence = (event.ocrEvidence ?? event.verbatimText)
            .map { TranscriptText.normalized($0) }
        let lowerLines = evidence.map { $0.lowercased() }
        let combined = ([TranscriptText.normalized(event.text)] + evidence)
            .joined(separator: " ")
            .lowercased()
        let application = event.application
        let service = [
            application?.browserService,
            application?.displayName,
            application?.windowTitle
        ]
        .compactMap { $0?.lowercased() }
        .joined(separator: " ")

        let isGoogle = service.contains("google") ||
            combined.contains("google search") ||
            combined.contains("google.com/search") ||
            combined.contains("find me a restaurant")
        let isAssistant = ["gemini", "chatgpt", "claude"].contains { service.contains($0) || combined.contains($0) }
        let hasAIEntry = combined.contains("ai mode") || combined.contains("ask anything")
        let hasDirections = combined.contains("directions")
        let hasOpenAddress = lowerLines.contains { line in
            line.hasPrefix("open") &&
                (line.contains("•") || line.contains("·") || line.contains("stations") || line.contains("väg"))
        }
        let bestForCount = lowerLines.filter { $0.contains("best for") }.count
        let menuCount = lowerLines.filter { $0.contains("menu highlights") }.count
        let goodToKnowCount = lowerLines.filter { $0.contains("good to know") }.count
        let allRestaurants = combined.contains("all restaurants")
        let tripAdvisor = combined.contains("tripadvisor")
        let resultCardCount = bestForCount + menuCount + goodToKnowCount +
            (allRestaurants ? 2 : 0) + (tripAdvisor ? 1 : 0)

        // Assistant states require explicit assistant evidence; a generic
        // "Ask anything" box on a Google page is not a conversation with Gemini.
        if isAssistant {
            let responseCues = ["thinking", "generating", "loading", "response", "answer", "worked for"]
            if responseCues.contains(where: { combined.contains($0) }) {
                return .assistantResponse
            }
            let composerCues = [
                "ask gemini", "ask chatgpt", "ask claude",
                "message gemini", "message chatgpt", "message claude",
                "type a message", "send a message", "send message",
                "write a prompt", "prompt gemini"
            ]
            if composerCues.contains(where: { combined.contains($0) }) ||
                (combined.contains("send") && combined.contains("prompt")) {
                return .composition
            }
            if event.kind == .inputActivity { return .composition }
        }

        if isGoogle {
            // A place panel is only a detail view when it shows explicit place
            // actions. "Best For" and "Menu Highlights" also appear inside
            // result cards, so they are not enough on their own.
            if hasDirections || (hasOpenAddress && resultCardCount <= 1) {
                return .detailView
            }
            if hasAIEntry && resultCardCount == 0 && !allRestaurants {
                return .searchResults
            }
            if resultCardCount >= 1 ||
                allRestaurants ||
                tripAdvisor ||
                combined.contains("search results") ||
                isGoogle {
                return .searchResults
            }
        }

        if hasDirections || hasOpenAddress || (bestForCount > 0 && menuCount > 0) {
            return .detailView
        }
        if combined.contains("document editing") ||
            service.contains("microsoft word") ||
            service.contains("pages") {
            return .documentEditing
        }
        if event.kind == .scrollOrTransition { return .scrolling }
        return .visualChange
    }

    private static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private struct ActivityAccumulator {
        var start: Double
        var end: Double
        var kind: TranscriptActivityTurn.ActivityKind
        var lastKind: TranscriptActivityTurn.ActivityKind
        var lastEvent: ScreenEvent?
        var screenEventIDs: [UUID] = []
        var contexts: [String] = []
        var summaries: [String] = []
        var ocr: [String] = []
        var rowIDs: [String] = []
        var confidenceValues: [Double] = []
        var sourceCount = 0

        init(event: ScreenEvent, kind: TranscriptActivityTurn.ActivityKind) {
            start = event.start
            end = max(event.end, event.start + 0.01)
            self.kind = kind
            lastKind = kind
            lastEvent = event
            add(event: event, kind: kind, end: end)
        }

        mutating func add(event: ScreenEvent, kind: TranscriptActivityTurn.ActivityKind, end: Double) {
            self.end = max(self.end, end)
            lastKind = kind
            lastEvent = event
            sourceCount += 1
            screenEventIDs.append(event.id)
            rowIDs.append("screen-\(event.id.uuidString)")
            if let context = event.application?.focusLabel, !contexts.contains(context) {
                contexts.append(context)
            }
            let summary = compactSummary(event.text)
            if !summary.isEmpty, !summaries.contains(summary) { summaries.append(summary) }
            for value in (event.ocrEvidence ?? event.verbatimText)
                where ScreenTextSalience.isSalient(value) {
                if !ocr.contains(value) { ocr.append(value) }
            }
            if let confidence = event.confidence { confidenceValues.append(confidence) }
        }

        func finish() -> TranscriptActivityTurn? {
            guard sourceCount > 0 else { return nil }
            let title = activityTitle()
            let summaryText = readableSummary()
            let confidence = confidenceValues.isEmpty ? 0.6 : confidenceValues.reduce(0, +) / Double(confidenceValues.count)
            return TranscriptActivityTurn(
                id: rowIDs.first ?? UUID().uuidString,
                start: start,
                end: max(end, start + 0.01),
                kind: kind,
                title: title,
                summary: summaryText,
                contexts: contexts,
                speakers: [],
                speech: "",
                speechRowIDs: [],
                screenEventIDs: screenEventIDs,
                evidenceRowIDs: rowIDs,
                ocrSummary: ScreenTextSalience.select(from: ocr, limit: 4),
                sourceCount: sourceCount,
                confidence: confidence
            )
        }

        private func visibleText() -> String {
            (ocr + summaries + (lastEvent?.ocrEvidence ?? lastEvent?.verbatimText ?? []))
                .joined(separator: " ")
                .lowercased()
        }

        private func activityTitle() -> String {
            let visible = visibleText()
            switch kind {
            case .searchResults:
                if visible.contains("best for") ||
                    visible.contains("menu highlights") ||
                    visible.contains("all restaurants") ||
                    visible.contains("tripadvisor") {
                    return "Browsing restaurant listings"
                }
                if visible.contains("ai mode") || visible.contains("ask anything") {
                    return "Search page and AI Mode"
                }
                return "Browsing search results"
            case .detailView:
                return visible.contains("directions") ? "Inspecting a place" : "Inspecting details"
            case .composition:
                return "Composing a prompt"
            case .assistantResponse:
                return "Reading assistant response"
            case .documentEditing:
                return "Editing a document"
            case .application:
                return "Switching application"
            case .navigation:
                return "Navigating"
            case .scrolling:
                return "Scrolling content"
            case .idle:
                return "Idle screen"
            case .visualChange, .activity:
                return "Visible activity"
            }
        }

        private func readableSummary() -> String {
            let visible = visibleText()
            switch kind {
            case .searchResults:
                if visible.contains("best for") ||
                    visible.contains("menu highlights") ||
                    visible.contains("all restaurants") ||
                    visible.contains("tripadvisor") {
                    return "Browses restaurant listings in Google Search."
                }
                if visible.contains("ai mode") || visible.contains("ask anything") {
                    return "Reviews the Google search page and its AI Mode search entry."
                }
                return "Browses and scrolls Google search results."
            case .detailView:
                if visible.contains("directions") {
                    return "Inspects restaurant details and directions."
                }
                return "Inspects detailed place or page content."
            case .composition:
                return "Composes or edits text in the active prompt field."
            case .assistantResponse:
                return "Waits for or reads an assistant response."
            case .documentEditing:
                return "Edits a document in the foreground application."
            case .application:
                return "Switches the foreground application."
            case .navigation:
                return "Navigates to new page or document content."
            case .scrolling:
                return "Scrolls through the current content."
            default:
                return summaries.first ?? "Visible activity recorded."
            }
        }

        private func compactSummary(_ text: String) -> String {
            let normalized = TranscriptText.normalized(text)
            let withoutCounts = normalized.replacingOccurrences(
                of: #"\s*\d+\s+OCR lines changed.*$"#,
                with: "",
                options: [.regularExpression, .caseInsensitive]
            )
            return String(withoutCounts.prefix(180))
        }
    }
}
