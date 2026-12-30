import Foundation

/// A first-pass multimodal transcript using Jefferson conventions for talk and
/// Mondada-style tiers for observable screen conduct.
///
/// This exporter is evidence-bound: it does not invent prosody, stress,
/// laughter, or overlap that the local recognizer cannot establish. Talk and
/// deterministic screen conduct remain on separate tiers, with inline
/// screenshot markers for the export writers.
public struct JeffersonMondadaExporter: TranscriptFormatting {
    private let prefix = 9
    private let speakerWidth = 6
    private let maxTextWidth = 92

    public init() {}

    public func render(document: TranscriptDocument) -> String {
        let lines = makeLines(document: document, figures: makeFigures(document))
        let labels = Dictionary(uniqueKeysWithValues: document.speakers.map { ($0.id, speakerLabel($0.label)) })

        var output: [String] = []
        for (index, line) in lines.enumerated() {
            let rendered = layout(
                line,
                number: index + 1,
                label: labels[line.speakerID] ?? "",
                isFirstLine: index == 0,
                extractEnd: document.duration
            )
            output.append(contentsOf: rendered)
        }
        return output.joined(separator: "\n") + "\n"
    }

    // MARK: - Model

    private struct Action {
        var tier: String
        var symbol: Character
        var start: Double
        var end: Double
        var text: String
        var anchorStart: Int?
        var anchorEnd: Int?
    }

    private struct Figure {
        var number: Int
        var time: Double
        var filename: String
        var caption: String
        var anchor: Int?
    }

    private struct Line {
        var start: Double
        var end: Double
        var speakerID: String
        var talk: String
        var actions: [Action]
        var figures: [Figure]
    }

    private func makeFigures(_ document: TranscriptDocument) -> [Figure] {
        TranscriptScreenshotIndex.make(document: document).map { screenshot in
            Figure(
                number: screenshot.figureNumber,
                time: screenshot.time,
                filename: screenshot.frameFilename,
                caption: screenshot.title,
                anchor: nil
            )
        }
    }

    private func makeLines(document: TranscriptDocument, figures: [Figure]) -> [Line] {
        let speakerLabels = Dictionary(uniqueKeysWithValues: document.speakers.map { ($0.id, $0.label) })
        let speechGroups = SpeechGroupingService.group(
            utterances: document.utterances,
            speakerLabels: speakerLabels,
            maximumGap: 1.6,
            maximumSpan: 24
        )
        let events = document.screenEvents.sorted { $0.start < $1.start }
        var result: [Line] = []

        for group in speechGroups {
            let start = max(0, group.start)
            let end = max(start + 0.05, group.end)
            let active = events.filter { $0.start < end && $0.end > start }
            var actions: [Action] = []
            for event in active {
                if let app = event.application {
                    actions.append(Action(tier: "app", symbol: "⌘", start: event.start, end: event.end, text: app.focusLabel, anchorStart: nil, anchorEnd: nil))
                }
                actions.append(Action(tier: "scr", symbol: "▣", start: event.start, end: event.end, text: TranscriptText.normalized(event.text), anchorStart: nil, anchorEnd: nil))
            }
            result.append(
                Line(
                    start: start,
                    end: end,
                    speakerID: group.speakerID,
                    talk: talk(text: group.text, confidence: group.confidence),
                    actions: actions,
                    figures: figures.filter { $0.time >= start && $0.time < end }
                )
            )
        }

        // Screen-only portions are represented as timed action lines. This is
        // the "no talk" path required for recordings in which nobody speaks.
        let speechSpans = speechGroups.map { ($0.start, max($0.start + 0.05, $0.end)) }
        let uncovered = events.filter { event in
            !speechSpans.contains { event.start < $1 && event.end > $0 }
        }
        let grouped = Dictionary(grouping: uncovered) { Int(($0.start * 10).rounded()) }
        for group in grouped.values.sorted(by: { ($0.map(\.start).min() ?? 0) < ($1.map(\.start).min() ?? 0) }) {
            let start = max(0, group.map(\.start).min() ?? 0)
            let end = max(start + 0.05, group.map(\.end).max() ?? start + 1)
            var cursor = start
            while cursor < end {
                let chunkEnd = min(end, cursor + 8)
                let active = group.filter { $0.start < chunkEnd && $0.end > cursor }
                var actions: [Action] = []
                for event in active {
                    if let app = event.application {
                        actions.append(Action(tier: "app", symbol: "⌘", start: event.start, end: event.end, text: app.focusLabel, anchorStart: nil, anchorEnd: nil))
                    }
                    actions.append(Action(tier: "scr", symbol: "▣", start: event.start, end: event.end, text: TranscriptText.normalized(event.text), anchorStart: nil, anchorEnd: nil))
                }
                result.append(
                    Line(
                        start: cursor,
                        end: chunkEnd,
                        speakerID: "",
                        talk: silence(chunkEnd - cursor),
                        actions: actions,
                        figures: figures.filter { $0.time >= cursor && $0.time < chunkEnd }
                    )
                )
                cursor = chunkEnd
            }
        }

        // Cover silence with explicit Jefferson pause lines so that an analyst
        // can see the passage of time rather than an unexplained gap.
        result.sort { $0.start < $1.start }
        var covered: [Line] = []
        var cursor = 0.0
        for var line in result {
            if line.start > cursor + 0.20 {
                let gap = line.start - cursor
                let parts = max(1, Int(ceil(gap / 8)))
                for index in 0..<parts {
                    let a = cursor + gap * Double(index) / Double(parts)
                    let b = cursor + gap * Double(index + 1) / Double(parts)
                    covered.append(
                        Line(
                            start: a,
                            end: b,
                            speakerID: "",
                            talk: silence(b - a),
                            actions: [],
                            figures: figures.filter { $0.time >= a && $0.time < b }
                        )
                    )
                }
            }
            if line.end <= line.start { line.end = line.start + 0.05 }
            covered.append(line)
            cursor = max(cursor, line.end)
        }
        if cursor < document.duration - 0.20 {
            let gap = document.duration - cursor
            let parts = max(1, Int(ceil(gap / 8)))
            for index in 0..<parts {
                let a = cursor + gap * Double(index) / Double(parts)
                let b = cursor + gap * Double(index + 1) / Double(parts)
                covered.append(
                    Line(
                        start: a,
                        end: b,
                        speakerID: "",
                        talk: silence(b - a),
                        actions: [],
                        figures: figures.filter { $0.time >= a && $0.time < b }
                    )
                )
            }
        }
        return covered
    }

    private func conciseOCR(_ event: ScreenEvent) -> [String] {
        var pool = event.ocrEvidence ?? event.verbatimText
        if let clusters = event.ocrClusters {
            pool = clusters.map(\.representativeText) + pool
        }
        return ScreenTextSalience.select(from: pool, limit: 3)
            .map { uncertainIfNeeded($0, confidence: event.confidence) }
    }

    private func uncertainIfNeeded(_ text: String, confidence: Double?) -> String {
        let normalized = TranscriptText.normalized(text)
        if let confidence, confidence < 0.55 {
            return "(\(normalized))"
        }
        return normalized
    }

    private func talk(_ utterance: Utterance) -> String {
        talk(text: utterance.text, confidence: utterance.confidence)
    }

    private func talk(text: String, confidence: Double?) -> String {
        let normalized = TranscriptText.normalized(text)
        guard !normalized.isEmpty else { return "[...]" }
        if let confidence, confidence < 0.72 { return "(\(normalized))" }
        return normalized
    }

    private func silence(_ duration: Double) -> String {
        duration < 0.20 ? "(.)" : String(format: "(%.1f)", duration)
    }

    // MARK: - Mondada fixed-column layout

    private func layout(
        _ line: Line,
        number: Int,
        label: String,
        isFirstLine: Bool,
        extractEnd: Double
    ) -> [String] {
        let prepared = prepareAnchors(line)
        let talkString = prepared.talk
        var rows: [String: [Int: Character]] = [:]
        var occupiedEnd: [String: Int] = [:]
        var seenText: [String: Set<String>] = [:]
        var tierCounts: [String: Int] = [:]

        func anchorColumn(_ anchor: Int) -> Int {
            guard let range = talkString.range(of: "{\(anchor)}") else { return 0 }
            let prefix = talkString[..<range.lowerBound]
            return prefix.count
        }

        // Tier rows are deliberately independent of the talk column. This is
        // how Mondada-style multimodal transcripts remain readable while still
        // allowing conduct and OCR evidence to be inspected alongside talk.
        for action in prepared.actions {
            let key = action.tier
            let text = action.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, !seenText[key, default: []].contains(text) else { continue }
            let maximum = key == "app" ? 1 : (key == "scr" ? 2 : (key == "ocr" ? 3 : Int.max))
            guard tierCounts[key, default: 0] < maximum else { continue }
            tierCounts[key, default: 0] += 1
            seenText[key, default: []].insert(text)
            let beginsBefore = action.start < line.start - 0.2
            let continuesAfter = action.end > line.end + 0.2
            // Mondada notation: >> marks an action already underway before the
            // extract; + marks the start or end of an action; ---> continues
            // into the next line, and --->> continues past the extract end.
            let prefix: String
            if beginsBefore {
                prefix = isFirstLine ? ">>" : "--->"
            } else {
                prefix = "+"
            }
            let suffix: String
            if continuesAfter {
                suffix = line.end >= extractEnd - 0.2 ? "--->>" : "--->"
            } else {
                suffix = "+"
            }
            var content = prefix
            content += text
            content += suffix
            let limit = key == "ocr" ? 120 : 100
            let bounded = content.count > limit ? String(content.prefix(limit - 1)) + "…" : content
            let startColumn = max(0, (occupiedEnd[key] ?? -2) + 2)
            rows[key, default: [:]][startColumn] = Character(" ")
            for (offset, character) in bounded.enumerated() {
                rows[key, default: [:]][startColumn + offset] = character
            }
            occupiedEnd[key] = startColumn + bounded.count - 1
        }

        for figure in prepared.figures {
            let column = anchorColumn(figure.anchor ?? 1)
            let key = "fig"
            let start = max(column, (occupiedEnd[key] ?? -2) + 2)
            let value = Array("#fig.\(figure.number)")
            for (offset, character) in value.enumerated() { rows[key, default: [:]][start + offset] = character }
            occupiedEnd[key] = max(occupiedEnd[key] ?? 0, start + value.count - 1)
        }

        // Remove anchors that are used only for layout, then output the talk.
        let displayTalk = talkString.replacingOccurrences(of: #"#?\{\d+\}"#, with: "", options: .regularExpression)
        let timestamp = Self.clock(line.start)
        let numberField = String(format: "%02d", number).padding(toLength: 4, withPad: " ", startingAt: 0)
        let speakerField = label.padding(toLength: speakerWidth, withPad: " ", startingAt: 0)
        var output = ["\(timestamp)  \(numberField)\(speakerField)\(displayTalk)"]
        let order = ["app", "scr", "ocr", "fig"]
        for key in order {
            guard let row = rows[key], !row.isEmpty else { continue }
            let width = (row.keys.max() ?? 0) + 1
            var chars = Array(repeating: Character(" "), count: max(1, width))
            for (column, character) in row where column >= 0 && column < chars.count { chars[column] = character }
            let value = String(chars).trimmingCharacters(in: .whitespaces)
            output.append(String(repeating: " ", count: prefix) + key.padding(toLength: speakerWidth, withPad: " ", startingAt: 0) + value)
        }
        return output
    }

    private struct Prepared {
        var talk: String
        var actions: [Action]
        var figures: [Figure]
    }

    /// Anchors are inserted at a stable proportional position within the
    /// recognized phrase. Each source event receives a unique anchor pair.
    private func prepareAnchors(_ line: Line) -> Prepared {
        var text = line.talk
        var actions = line.actions
        var figures = line.figures

        struct Marker {
            var time: Double
            var kind: Int // 0 = action start, 1 = action end, 2 = figure
            var index: Int
            var anchor: Int
            var position: Int
        }
        var markers: [Marker] = []
        var nextAnchor = 1
        for (index, action) in actions.enumerated() {
            markers.append(Marker(time: action.start, kind: 0, index: index, anchor: nextAnchor, position: 0)); nextAnchor += 1
            markers.append(Marker(time: action.end, kind: 1, index: index, anchor: nextAnchor, position: 0)); nextAnchor += 1
        }
        for (index, figure) in figures.enumerated() {
            markers.append(Marker(time: figure.time, kind: 2, index: index, anchor: nextAnchor, position: 0)); nextAnchor += 1
        }
        // Insert from right to left so earlier character offsets stay valid.
        for markerIndex in markers.indices {
            let ratio = min(1, max(0, (markers[markerIndex].time - line.start) / max(0.05, line.end - line.start)))
            markers[markerIndex].position = min(text.count, Int((Double(text.count) * ratio).rounded()))
        }
        for var marker in markers.sorted(by: { $0.position > $1.position }) {
            if marker.kind == 2 {
                marker.position = nearestWordBoundary(marker.position, in: text)
            }
            let position = text.index(text.startIndex, offsetBy: min(marker.position, text.count))
            let token = marker.kind == 2 ? "#{\(marker.anchor)}" : "{\(marker.anchor)}"
            text.insert(contentsOf: token, at: position)
        }
        for marker in markers {
            switch marker.kind {
            case 0: actions[marker.index].anchorStart = marker.anchor
            case 1: actions[marker.index].anchorEnd = marker.anchor
            case 2: figures[marker.index].anchor = marker.anchor
            default: break
            }
        }
        return Prepared(talk: text, actions: actions, figures: figures)
    }

    // MARK: - Notes and sidecar data

    private func nearestWordBoundary(_ position: Int, in text: String) -> Int {
        let characters = Array(text)
        guard !characters.isEmpty else { return 0 }
        let clamped = min(max(0, position), characters.count)
        for offset in 0...16 {
            let left = clamped - offset
            if left > 0, left < characters.count, characters[left].isWhitespace {
                return left
            }
            let right = clamped + offset
            if right > 0, right < characters.count, characters[right].isWhitespace {
                return right
            }
        }
        return clamped
    }

    // MARK: - Formatting

    public static func clock(_ seconds: Double) -> String {
        let value = max(0, seconds)
        let minutes = Int(value) / 60
        let remainder = value - Double(minutes * 60)
        return String(format: "%d:%04.1f", minutes, remainder)
    }

    private func speakerLabel(_ value: String) -> String {
        let compact = value.uppercased().filter { $0.isLetter || $0.isNumber || $0 == "?" }
        return String(compact.prefix(3))
    }
}
