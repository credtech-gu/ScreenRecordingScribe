import Foundation

/// A screen-space observation produced by Vision, independent of any language
/// model. OCR text is evidence; the sentence produced from these observations
/// is an explicitly reviewable interpretation.
public struct VisualTextSpan: Codable, Equatable, Sendable {
    public var text: String
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var confidence: Double?

    public init(text: String, x: Double, y: Double, width: Double, height: Double, confidence: Double? = nil) {
        self.text = text
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.confidence = confidence
    }

    public var centerX: Double { x + width / 2 }
    public var centerY: Double { y + height / 2 }
}

public enum VisualScreenRegion: String, Codable, Equatable, Sendable {
    case titleBar
    case upperLeft
    case upperCenter
    case upperRight
    case middleLeft
    case middleCenter
    case middleRight
    case lowerLeft
    case lowerCenter
    case lowerRight
    case wholeScreen

    public var phrase: String {
        switch self {
        case .titleBar: "title and toolbar area"
        case .upperLeft: "upper-left area"
        case .upperCenter: "upper-centre area"
        case .upperRight: "upper-right area"
        case .middleLeft: "left side of the window"
        case .middleCenter: "central area of the window"
        case .middleRight: "right side of the window"
        case .lowerLeft: "lower-left area"
        case .lowerCenter: "lower-centre area"
        case .lowerRight: "lower-right area"
        case .wholeScreen: "whole screen"
        }
    }

    public static func from(_ span: VisualTextSpan) -> VisualScreenRegion {
        if span.centerY > 0.82 { return .titleBar }
        let x = span.centerX
        let y = span.centerY
        let horizontal: Int = x < 0.34 ? 0 : (x > 0.66 ? 2 : 1)
        if y > 0.56 {
            return [.upperLeft, .upperCenter, .upperRight][horizontal]
        }
        if y > 0.26 {
            return [.middleLeft, .middleCenter, .middleRight][horizontal]
        }
        return [.lowerLeft, .lowerCenter, .lowerRight][horizontal]
    }
}

public struct VisualFrameObservation: Equatable, Sendable {
    public var time: Double
    public var lines: [VisualTextSpan]
    public var classifications: [String]
    public var changedFraction: Double
    public var changedRegion: VisualScreenRegion?
    public var frameFilename: String?

    public init(
        time: Double,
        lines: [VisualTextSpan],
        classifications: [String] = [],
        changedFraction: Double = 0,
        changedRegion: VisualScreenRegion? = nil,
        frameFilename: String? = nil
    ) {
        self.time = time
        self.lines = lines
        self.classifications = classifications
        self.changedFraction = changedFraction
        self.changedRegion = changedRegion
        self.frameFilename = frameFilename
    }

    public var visibleText: [String] {
        var seen = Set<String>()
        return lines
            .sorted {
                if abs($0.centerY - $1.centerY) > 0.02 { return $0.centerY > $1.centerY }
                return $0.centerX < $1.centerX
            }
            .compactMap {
                let text = TranscriptText.normalized($0.text)
                guard !text.isEmpty, seen.insert(text).inserted else { return nil }
                return text
            }
    }

    public var titleText: String? {
        // A screen-recording has no accessibility tree, so the menu-bar row is
        // the best deterministic proxy for the active application. Stay in the
        // top 4% of the frame and require a short, left-hand label; body text
        // from a scrolled page is not a window title.
        let menuCandidates = lines.filter { $0.centerY > 0.96 && $0.centerX < 0.55 }
        let source = menuCandidates.isEmpty ? [] : menuCandidates
        for span in source.sorted(by: { $0.centerX < $1.centerX }) {
            let text = TranscriptText.normalized(span.text)
            if !text.isEmpty && text.count <= 64 { return text }
        }
        return nil
    }
}

public struct VisualObservationDescription: Equatable, Sendable {
    public var kind: ScreenEventKind
    public var text: String
    public var verbatimText: [String]
    public var confidence: Double?

    public init(kind: ScreenEventKind, text: String, verbatimText: [String], confidence: Double? = nil) {
        self.kind = kind
        self.text = text
        self.verbatimText = verbatimText
        self.confidence = confidence
    }
}

/// Composes neutral, auditable descriptions from local visual evidence. It
/// deliberately avoids asserting intention or identity. The output is useful
/// and requires no external model.
public enum VisualDescriptionEngine {
    public static func describe(
        previous: VisualFrameObservation?,
        current: VisualFrameObservation,
        forceSnapshot: Bool = false
    ) -> VisualObservationDescription? {
        let analysis = previous.map { OCRDeltaAnalyzer.analyze(previous: $0, current: current) }
        return describe(previous: previous, current: current, delta: analysis, forceSnapshot: forceSnapshot)
    }

    public static func describe(
        previous: VisualFrameObservation?,
        current: VisualFrameObservation,
        delta: OCRDeltaAnalysis?,
        forceSnapshot: Bool = false
    ) -> VisualObservationDescription? {
        describe(
            previous: previous,
            current: current,
            delta: delta,
            previousApplication: previous.flatMap { ApplicationContextAnalyzer.infer(from: $0) },
            currentApplication: ApplicationContextAnalyzer.infer(from: current),
            forceSnapshot: forceSnapshot
        )
    }

    public static func describe(
        previous: VisualFrameObservation?,
        current: VisualFrameObservation,
        delta: OCRDeltaAnalysis?,
        previousApplication: VisualApplicationContext?,
        currentApplication: VisualApplicationContext?,
        forceSnapshot: Bool = false
    ) -> VisualObservationDescription? {
        let currentText = current.visibleText
        let previousText = previous?.visibleText ?? []
        let appeared = Set(delta?.appearedTexts ?? [])
        let disappeared = Set(delta?.disappearedTexts ?? [])
        let clusters = (delta?.clusters ?? []).filter { isUsableOCRText($0.representativeText) }
        let textChanged = (delta?.totalChangeCount ?? 0) > 0
        let meaningfulVisualChange = current.changedFraction >= 0.035
        guard let previous else {
            return initialDescription(current)
        }
        guard forceSnapshot || textChanged || meaningfulVisualChange else { return nil }

        if let transition = ApplicationContextAnalyzer.transition(from: previousApplication, to: currentApplication) {
            return VisualObservationDescription(
                kind: .applicationFocus,
                text: transition,
                verbatimText: conciseTexts(clusters: clusters, fallback: []),
                confidence: currentApplication?.confidence
            )
        }

        // Application changes are the organising context for screen activity.
        // If focus remains stable, a content change is described as occurring
        // within that application rather than as unrelated page churn.
        var applicationClause = ""
        if let app = currentApplication {
            applicationClause = " The change occurs in \(app.focusLabel)"
            if let title = app.windowTitle, !title.isEmpty {
                applicationClause += ", with \(TranscriptText.quoted(shorten(title, limit: 72))) visible"
            }
            applicationClause += "."
        }

        let replacements = pairedTextChanges(
            appeared: Array(appeared),
            disappeared: Array(disappeared),
            current: current,
            previous: previous
        )
        if let delta, delta.isSearchResultChurn {
            let oldResults = searchResultLines(previous)
            let newResults = searchResultLines(current)
            var sentence: String
            if !newResults.isEmpty {
                sentence = "The search results refresh with a new set of listings"
                if let first = newResults.first {
                    sentence += ", headed by \(quote(shorten(first.text, limit: 72)))"
                }
            } else if !oldResults.isEmpty {
                sentence = "The previous search results are replaced by page content in the \(delta.dominantRegion?.phrase ?? "central area")"
                if let first = delta.clusters.first {
                    sentence += ", beginning with \(quote(shorten(first.representativeText, limit: 72)))"
                }
            } else {
                sentence = "A large block of search-result text is replaced in the \(delta.dominantRegion?.phrase ?? "central area")"
            }
            sentence += ". \(delta.totalChangeCount) OCR lines changed across the results region."
            sentence += applicationClause
            return VisualObservationDescription(
                kind: .scrollOrTransition,
                text: sentence,
                verbatimText: Array(clusters.prefix(3).map(\.representativeText)),
                confidence: averageConfidence(current.lines)
            )
        }

        if let delta, delta.isPageChurn {
            let region = delta.dominantRegion ?? current.changedRegion ?? .middleCenter
            var sentence = "A large block of page text is replaced in the \(region.phrase)"
            if let first = clusters.first(where: { $0.kind == .appeared || $0.kind == .changed }) {
                sentence += ", beginning with \(quote(shorten(first.representativeText, limit: 84)))"
            }
            sentence += "."
            sentence += " \(delta.totalChangeCount) OCR lines changed."
            sentence += applicationClause
            return VisualObservationDescription(
                kind: .scrollOrTransition,
                text: sentence,
                verbatimText: clusters.prefix(3).map(\.representativeText).filter { !$0.isEmpty },
                confidence: averageConfidence(current.lines)
            )
        }

        let oldTitle = previous.titleText
        let newTitle = current.titleText
        let titleChanged: Bool = {
            guard let oldTitle, let newTitle else { return (oldTitle == nil) != (newTitle == nil) }
            return oldTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != newTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }()

        if titleChanged, let newTitle {
            var sentence = "The window title area changes"
            if let oldTitle, !oldTitle.isEmpty {
                sentence += " from \(quote(shorten(oldTitle))) to \(quote(shorten(newTitle)))"
            } else {
                sentence += " and now shows \(quote(shorten(newTitle)))"
            }
            sentence += "."
            sentence += visualClause(current, includeClassification: true)
            return VisualObservationDescription(
                kind: .applicationOrWindow,
                text: sentence,
                verbatimText: conciseTexts(clusters: clusters, fallback: Array(appeared) + Array(disappeared)),
                confidence: averageConfidence(current.lines)
            )
        }

        if replacements.count == 1, let change = replacements.first {
            let region = region(for: change.new, in: current)
            let sentence = "Text in the \(region.phrase) changes from \(quote(shorten(change.old.text))) to \(quote(shorten(change.new.text))).\(visualClause(current))"
            return VisualObservationDescription(
                kind: .textChanged,
                text: sentence,
                verbatimText: [change.new.text],
                confidence: averageConfidence([change.new])
            )
        }

        if !appeared.isEmpty && disappeared.isEmpty {
            let sorted = current.lines.filter { appeared.contains(TranscriptText.normalized($0.text)) }
            let region = sorted.first.map(VisualScreenRegion.from) ?? current.changedRegion ?? .middleCenter
            let examples = sorted.prefix(2).map { quote(shorten($0.text)) }.joined(separator: ", ")
            let noun = sorted.count == 1 ? "New text appears" : "New lines of text appear"
            return VisualObservationDescription(
                kind: .textAppeared,
                text: "\(noun) in the \(region.phrase): \(examples).\(visualClause(current))",
                verbatimText: conciseTexts(clusters: clusters, fallback: Array(appeared)),
                confidence: averageConfidence(sorted)
            )
        }

        if !disappeared.isEmpty && appeared.isEmpty {
            let vanished = previous.lines.filter { disappeared.contains(TranscriptText.normalized($0.text)) }
            if vanished.isEmpty { return nil }
            let region = vanished.first.map(VisualScreenRegion.from) ?? current.changedRegion ?? .middleCenter
            let examples = vanished.prefix(2).map { quote(shorten($0.text)) }.joined(separator: ", ")
            return VisualObservationDescription(
                kind: .textDisappeared,
                text: "Text disappears from the \(region.phrase): \(examples).\(visualClause(current))",
                verbatimText: conciseTexts(clusters: clusters, fallback: Array(disappeared)),
                confidence: averageConfidence(vanished)
            )
        }

        if !appeared.isEmpty || !disappeared.isEmpty {
            let anchor = current.lines.first { appeared.contains(TranscriptText.normalized($0.text)) }
            let region = anchor.map(VisualScreenRegion.from) ?? current.changedRegion ?? .middleCenter
            var sentence = "The text in the \(region.phrase) is substantially replaced"
            if let anchor, !anchor.text.isEmpty {
                sentence += ", with the first new line \(quote(shorten(anchor.text)))"
            }
            sentence += "."
            sentence += visualClause(current, includeClassification: true)
            return VisualObservationDescription(
                kind: current.changedFraction >= 0.20 || appeared.count + disappeared.count > 3 ? .scrollOrTransition : .textChanged,
                text: sentence,
                verbatimText: conciseTexts(clusters: clusters, fallback: Array(appeared) + Array(disappeared)),
                confidence: averageConfidence(current.lines)
            )
        }

        let region = current.changedRegion ?? .wholeScreen
        var sentence: String
        if current.changedFraction >= 0.45 {
            sentence = "Most of the screen changes visually at once."
        } else if current.changedFraction >= 0.12 {
            sentence = "The \(region.phrase) changes substantially."
        } else {
            sentence = "A visual change appears in the \(region.phrase)."
        }
        if !currentText.isEmpty && currentText == previousText {
            sentence += " The recognised on-screen text remains unchanged."
        }
        sentence += visualClause(current, includeClassification: true)
        return VisualObservationDescription(
            kind: current.changedFraction >= 0.45 ? .applicationOrWindow : .visualChange,
            text: sentence,
            verbatimText: [],
            confidence: averageConfidence(current.lines)
        )
    }

    private static func initialDescription(_ current: VisualFrameObservation) -> VisualObservationDescription {
        var sentence = "The recording opens on a screen"
        let visible = current.visibleText
        if let title = current.titleText {
            sentence += " labelled \(quote(shorten(title)))"
        } else if let first = visible.first {
            sentence += " containing \(quote(shorten(first)))"
        }
        if visible.count > 1 {
            sentence += " with \(visible.count) recognised text regions"
        }
        sentence += "."
        sentence += visualClause(current, includeClassification: true)
        return VisualObservationDescription(
            kind: .screen,
            text: sentence,
            verbatimText: visible,
            confidence: averageConfidence(current.lines)
        )
    }

    private static func pairedTextChanges(
        appeared: [String],
        disappeared: [String],
        current: VisualFrameObservation,
        previous: VisualFrameObservation?
    ) -> [(old: VisualTextSpan, new: VisualTextSpan)] {
        guard let previous else { return [] }
        var oldSpans = previous.lines.filter { disappeared.contains(TranscriptText.normalized($0.text)) }
        let newSpans = current.lines.filter { appeared.contains(TranscriptText.normalized($0.text)) }
        var used = Set<Int>()
        var result: [(VisualTextSpan, VisualTextSpan)] = []
        for old in oldSpans {
            let candidates = newSpans.enumerated().filter { !used.contains($0.offset) }
            guard let best = candidates.min(by: {
                distance(old, $0.element) < distance(old, $1.element)
            }) else { continue }
            let sameRegion = VisualScreenRegion.from(old) == VisualScreenRegion.from(best.element)
            guard sameRegion || distance(old, best.element) < 0.17 else { continue }
            used.insert(best.offset)
            result.append((old, best.element))
        }
        oldSpans.removeAll()
        return result
    }

    private static func region(for span: VisualTextSpan, in frame: VisualFrameObservation) -> VisualScreenRegion {
        VisualScreenRegion.from(span)
    }

    private static func distance(_ lhs: VisualTextSpan, _ rhs: VisualTextSpan) -> Double {
        let dx = lhs.centerX - rhs.centerX
        let dy = lhs.centerY - rhs.centerY
        return (dx * dx + dy * dy).squareRoot()
    }

    private static func visualClause(_ frame: VisualFrameObservation, includeClassification: Bool = false) -> String {
        var components: [String] = []
        if includeClassification {
            let labels = frame.classifications
                .map { $0.replacingOccurrences(of: "_", with: " ") }
                .filter { !$0.isEmpty }
                .prefix(4)
            if !labels.isEmpty {
                components.append("Vision image signals include \(labels.joined(separator: ", "))")
            }
        }
        return components.isEmpty ? "" : " " + components.joined(separator: ". ") + "."
    }

    private static func averageConfidence(_ spans: [VisualTextSpan]) -> Double? {
        let values = spans.compactMap(\.confidence)
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    private static func quote(_ text: String) -> String {
        TranscriptText.quoted(text)
    }

    private static func shorten(_ text: String, limit: Int = 96) -> String {
        let normalized = TranscriptText.normalized(text)
        guard normalized.count > limit else { return normalized }
        return String(normalized.prefix(limit - 1)) + "…"
    }


    private static func isUsableOCRText(_ text: String) -> Bool {
        TranscriptText.isPlausibleOCRText(text)
    }

    private static func conciseTexts(clusters: [OCRDeltaCluster], fallback: [String]) -> [String] {
        guard !clusters.isEmpty else {
            return Array(fallback.prefix(4))
        }
        return clusters
            .sorted {
                if $0.region != $1.region { return $0.region.phrase < $1.region.phrase }
                return $0.representativeText < $1.representativeText
            }
            .prefix(4)
            .map(\.representativeText)
            .filter { !$0.isEmpty }
    }

    private static func searchResultLines(_ frame: VisualFrameObservation) -> [VisualTextSpan] {
        frame.lines.filter { span in
            let text = TranscriptText.normalized(span.text).lowercased()
            guard span.centerY < 0.82, text.count >= 20 else { return false }
            let cues = ["restaurant", "review", "reviews", "tripadvisor", "yelp", "best for", "menu", "open ", "closed ", "directions", "website", "km", "mi", "kr "]
            return cues.contains { text.contains($0) }
        }
        .sorted { $0.centerY > $1.centerY }
    }

    /// Filters OCR churn caused by one-character recognition differences. The
    /// baseline remains complete; later events keep only genuinely new or
    /// materially different strings.
    private static func filterOCRNoise(_ candidates: Set<String>, against known: Set<String>) -> Set<String> {
        candidates.reduce(into: Set<String>()) { result, candidate in
            let value = TranscriptText.normalized(candidate)
            guard value.count >= 3 else { return }
            // Ignore a new OCR line only when an existing line is strongly
            // similar. New interface labels and new sentences must survive.
            if known.contains(where: { stronglySimilarOCR($0, value) }) { return }
            result.insert(candidate)
        }
    }

    private static func stronglySimilarOCR(_ lhs: String, _ rhs: String) -> Bool {
        let a = normalizedComparisonKey(lhs)
        let b = normalizedComparisonKey(rhs)
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return true }
        let aw = a.split(separator: " ")
        let bw = b.split(separator: " ")
        guard aw.count >= 5, bw.count >= 5 else { return false }
        let shared = Set(aw).intersection(Set(bw)).count
        let total = max(aw.count, bw.count)
        let overlap = Double(shared) / Double(total)
        if overlap >= 0.78 { return true }
        let shorter = min(a.count, b.count)
        let longer = max(a.count, b.count)
        return shorter >= 30 && Double(shorter) / Double(longer) >= 0.90 && a.prefix(48) == b.prefix(48)
    }

    private static func normalizedComparisonKey(_ text: String) -> String {
        TranscriptText.comparisonKey(text)
    }

    private static func isEmptyTitleChange(_ old: String?, _ new: String?) -> Bool {
        switch (old, new) {
        case let (old?, new?):
            return TranscriptText.normalized(old)
                .caseInsensitiveCompare(TranscriptText.normalized(new)) != .orderedSame
        case (nil, nil):
            return false
        default:
            return true
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        let normalized = TranscriptText.normalized(self)
        return normalized.isEmpty ? nil : normalized
    }
}
