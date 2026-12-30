import Foundation

/// A logical activity turn: consecutive speech by one speaker and/or a run of
/// screen events in one application/service context. This is the presentation
/// layer used by the turn table and the reading view; the raw rows remain the
/// editable evidence.
public struct TranscriptTurn: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable {
        case talk = "Talk"
        case screen = "Activity"
        case mixed = "Talk + Activity"
    }

    public var id: String
    public var start: Double
    public var end: Double
    public var speakers: [String]
    public var contexts: [String]
    public var speech: String
    public var screenSummary: String
    public var ocrSummary: [String]
    public var rowIDs: [String]
    public var sourceCount: Int

    public var kind: Kind {
        let hasTalk = !speech.isEmpty
        let hasScreen = !screenSummary.isEmpty || !ocrSummary.isEmpty
        if hasTalk && hasScreen { return .mixed }
        return hasTalk ? .talk : .screen
    }

    public var speakerLabel: String {
        speakers.isEmpty ? "—" : speakers.joined(separator: " / ")
    }

    public var contextLabel: String {
        contexts.isEmpty ? "—" : contexts.joined(separator: " · ")
    }

    public var speakerOrContext: String {
        switch kind {
        case .talk: speakerLabel
        case .screen: contextLabel
        case .mixed:
            [speakerLabel, contextLabel].filter { $0 != "—" }.joined(separator: " · ")
        }
    }

    public var primaryText: String {
        switch kind {
        case .talk:
            speech
        case .screen:
            screenSummary
        case .mixed:
            [speech, screenSummary].filter { !$0.isEmpty }.joined(separator: "  ")
        }
    }

    public var timeRange: String {
        "\(start.transcriptClock)–\(end.transcriptClock)"
    }
}

public enum TranscriptTurnBuilder {
    public static func build(
        from document: TranscriptDocument,
        speechGap: Double = 1.8,
        screenGap: Double = 22,
        mixGap: Double = 2.5,
        maximumTurnDuration: Double = 48
    ) -> [TranscriptTurn] {
        let rows = document.rows
        guard !rows.isEmpty else { return [] }

        var turns: [TranscriptTurn] = []
        var current: Builder?

        func flush() {
            if let current, let turn = current.finish() {
                turns.append(turn)
            }
            current = nil
        }

        for row in rows {
            if let active = current, shouldBreak(
                active,
                row: row,
                speechGap: speechGap,
                screenGap: screenGap,
                mixGap: mixGap,
                maximumTurnDuration: maximumTurnDuration
            ) {
                flush()
            }
            if current == nil {
                current = Builder(row: row)
            } else {
                current?.add(row)
            }
        }
        flush()
        return turns
    }

    private static func shouldBreak(
        _ current: Builder,
        row: TranscriptRow,
        speechGap: Double,
        screenGap: Double,
        mixGap: Double,
        maximumTurnDuration: Double
    ) -> Bool {
        if row.start - current.end > gapLimit(
            current: current,
            row: row,
            speechGap: speechGap,
            screenGap: screenGap,
            mixGap: mixGap
        ) {
            return true
        }
        if row.start - current.start > maximumTurnDuration { return true }

        switch row.kind {
        case .speech:
            if !current.speakers.isEmpty && !current.speakers.contains(row.speaker) {
                return true
            }
            if current.speakers.isEmpty && row.start - current.end > mixGap {
                return true
            }
        case .screen:
            let context = row.context ?? "Screen"
            if let last = current.lastContext,
               last != context,
               row.start - current.end > mixGap {
                return true
            }
            if current.speakers.isEmpty && current.lastKind == .screen, let last = current.lastContext,
               last == context, row.start - current.end > screenGap {
                return true
            }
        }
        return false
    }

    private static func gapLimit(
        current: Builder,
        row: TranscriptRow,
        speechGap: Double,
        screenGap: Double,
        mixGap: Double
    ) -> Double {
        if current.speakers.isEmpty,
           row.kind == .screen,
           row.context == current.lastContext {
            return screenGap
        }
        if row.kind == .speech && current.lastKind == .speech {
            return speechGap
        }
        return mixGap
    }

    private struct Builder {
        var start: Double
        var end: Double
        var speakers: [String] = []
        var contexts: [String] = []
        var speechPieces: [String] = []
        var screenPieces: [String] = []
        var ocrPieces: [String] = []
        var ocrSeen = Set<String>()
        var rowIDs: [String] = []
        var sourceCount = 0
        var lastKind: TranscriptRow.Kind
        var lastContext: String?

        init(row: TranscriptRow) {
            start = row.start
            end = row.end
            lastKind = row.kind
            lastContext = row.context
            add(row)
        }

        mutating func add(_ row: TranscriptRow) {
            start = min(start, row.start)
            end = max(end, row.end)
            sourceCount += 1
            rowIDs.append(row.id)
            lastKind = row.kind
            switch row.kind {
            case .speech:
                if !row.speaker.isEmpty && !speakers.contains(row.speaker) {
                    speakers.append(row.speaker)
                }
                let text = TranscriptText.normalized(row.content)
                if !text.isEmpty { speechPieces.append(text) }
            case .screen:
                let context = row.context ?? "Screen"
                if !contexts.contains(context) { contexts.append(context) }
                lastContext = context
                let description = TranscriptText.normalized(row.content)
                if !description.isEmpty, !screenPieces.contains(description) {
                    screenPieces.append(description)
                }
                for text in row.verbatimText
                    .split(separator: "|")
                    .map({ TranscriptText.normalized(String($0)) })
                    where !text.isEmpty {
                    let key = TranscriptText.comparisonKey(text)
                    if ocrSeen.insert(key).inserted {
                        ocrPieces.append(text)
                    }
                }
            }
        }

        func finish() -> TranscriptTurn? {
            guard sourceCount > 0 else { return nil }
            let speech = speechPieces.joined(separator: " ")
            let screen = screenPieces.prefix(3).joined(separator: " · ")
            return TranscriptTurn(
                id: rowIDs.first ?? UUID().uuidString,
                start: start,
                end: max(end, start),
                speakers: speakers,
                contexts: contexts,
                speech: speech,
                screenSummary: screen,
                ocrSummary: Array(ocrPieces.prefix(4)),
                rowIDs: rowIDs,
                sourceCount: sourceCount
            )
        }
    }
}
