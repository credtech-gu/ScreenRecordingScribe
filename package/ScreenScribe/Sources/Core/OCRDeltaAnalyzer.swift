import Foundation

public struct OCRDeltaAnalysis: Equatable, Sendable {
    public var clusters: [OCRDeltaCluster]
    public var appearedTexts: [String]
    public var disappearedTexts: [String]
    public var changedTexts: [String]
    public var totalChangeCount: Int
    public var changedSpan: ClosedRange<Double>?
    public var dominantRegion: VisualScreenRegion?
    public var isSearchResultChurn: Bool
    public var isPageChurn: Bool

    public init(
        clusters: [OCRDeltaCluster],
        appearedTexts: [String],
        disappearedTexts: [String],
        changedTexts: [String],
        totalChangeCount: Int,
        changedSpan: ClosedRange<Double>?,
        dominantRegion: VisualScreenRegion?,
        isSearchResultChurn: Bool,
        isPageChurn: Bool
    ) {
        self.clusters = clusters
        self.appearedTexts = appearedTexts
        self.disappearedTexts = disappearedTexts
        self.changedTexts = changedTexts
        self.totalChangeCount = totalChangeCount
        self.changedSpan = changedSpan
        self.dominantRegion = dominantRegion
        self.isSearchResultChurn = isSearchResultChurn
        self.isPageChurn = isPageChurn
    }
}

/// Matches OCR spans between two sampled frames, pairs fuzzy text changes,
/// and groups the result into screen-space clusters. It intentionally works on
/// positions and text together: a word moving by a few pixels is not treated as
/// a new word, while a search-results column replacing its contents is treated
/// as one page-level action rather than dozens of independent OCR events.
public enum OCRDeltaAnalyzer {
    private struct Candidate {
        var kind: OCRDeltaKind
        var old: VisualTextSpan?
        var new: VisualTextSpan?
        var region: VisualScreenRegion
        var similarity: Double
        var confidence: Double?
    }

    public static func analyze(
        previous: VisualFrameObservation,
        current: VisualFrameObservation
    ) -> OCRDeltaAnalysis {
        var oldSpans = previous.lines
        var newSpans = current.lines
        var exactPairs: [(VisualTextSpan, VisualTextSpan)] = []

        // 1. Exact canonical matches, regardless of small OCR position changes.
        for new in newSpans {
            let key = canonical(new.text)
            guard !key.isEmpty else { continue }
            let candidates = oldSpans.enumerated().filter { canonical($0.element.text) == key }
            guard let best = candidates.min(by: { spatialDistance($0.element, new) < spatialDistance($1.element, new) }) else { continue }
            exactPairs.append((best.element, new))
            oldSpans.remove(at: best.offset)
        }
        if let index = newSpans.indices.first(where: { _ in false }) {
            _ = index
        }
        let exactNewKeys = Set(exactPairs.map { canonical($0.1.text) })
        var consumedNew = Set<Int>()
        for (index, span) in newSpans.enumerated() where exactNewKeys.contains(canonical(span.text)) {
            consumedNew.insert(index)
        }
        newSpans = newSpans.enumerated().filter { !consumedNew.contains($0.offset) }.map(\.element)

        // 2. Fuzzy changed pairs. Spatial proximity prevents unrelated lines of
        // a results page from being paired merely because they share words.
        var fuzzyCandidates: [(oldIndex: Int, newIndex: Int, similarity: Double, distance: Double)] = []
        for (oldIndex, old) in oldSpans.enumerated() {
            for (newIndex, new) in newSpans.enumerated() {
                let similarity = textSimilarity(old.text, new.text)
                let distance = spatialDistance(old, new)
                let sameRegion = VisualScreenRegion.from(old) == VisualScreenRegion.from(new)
                guard similarity >= 0.44, sameRegion || distance < 0.18 else { continue }
                fuzzyCandidates.append((oldIndex, newIndex, similarity, distance))
            }
        }
        fuzzyCandidates.sort {
            if abs($0.similarity - $1.similarity) > 0.001 { return $0.similarity > $1.similarity }
            return $0.distance < $1.distance
        }
        var usedOld = Set<Int>()
        var usedNew = Set<Int>()
        var candidates: [Candidate] = []
        for pair in fuzzyCandidates {
            guard !usedOld.contains(pair.oldIndex), !usedNew.contains(pair.newIndex) else { continue }
            usedOld.insert(pair.oldIndex)
            usedNew.insert(pair.newIndex)
            let old = oldSpans[pair.oldIndex]
            let new = newSpans[pair.newIndex]
            candidates.append(
                Candidate(
                    kind: .changed,
                    old: old,
                    new: new,
                    region: VisualScreenRegion.from(new),
                    similarity: pair.similarity,
                    confidence: new.confidence
                )
            )
        }

        for (index, span) in oldSpans.enumerated() where !usedOld.contains(index) {
            let value = TranscriptText.normalized(span.text)
            guard value.count >= 3 else { continue }
            candidates.append(Candidate(kind: .disappeared, old: span, new: nil, region: VisualScreenRegion.from(span), similarity: 0, confidence: span.confidence))
        }
        for (index, span) in newSpans.enumerated() where !usedNew.contains(index) {
            let value = TranscriptText.normalized(span.text)
            guard value.count >= 3 else { continue }
            candidates.append(Candidate(kind: .appeared, old: nil, new: span, region: VisualScreenRegion.from(span), similarity: 0, confidence: span.confidence))
        }

        let filteredCandidates = candidates.filter { candidate in
            let span = candidate.new ?? candidate.old
            guard let span else { return false }
            let value = TranscriptText.normalized(span.text)
            let confidence = span.confidence ?? (candidate.confidence ?? 0)
            if isLikelyOCRNoise(value), confidence < 0.92 { return false }
            if candidate.kind != .changed && value.count <= 3 { return false }
            return true
        }
        var clusters = makeClusters(filteredCandidates)
        clusters.removeAll { cluster in
            if cluster.kind == .changed,
               cluster.oldTexts.count == 1, cluster.newTexts.count == 1,
               let old = cluster.oldTexts.first, let new = cluster.newTexts.first,
               (
                    textSimilarity(old, new) >= 0.88 ||
                    (textSimilarity(old, new) >= 0.78 && transcriptDelta(old, new) <= 2)
               ) {
                return true
            }
            guard cluster.kind != .changed, cluster.count <= 2 else { return false }
            let text = TranscriptText.comparisonKey(cluster.representativeText)
            guard text.count <= 16 else { return false }
            let previousHasNearby = previous.lines.contains { span in
                abs(span.centerY - (cluster.y ?? span.centerY)) < 0.055 &&
                abs(span.centerX - (cluster.x ?? span.centerX)) < 0.18 &&
                textSimilarity(span.text, cluster.representativeText) >= 0.55
            }
            let currentHasNearby = current.lines.contains { span in
                abs(span.centerY - (cluster.y ?? span.centerY)) < 0.055 &&
                abs(span.centerX - (cluster.x ?? span.centerX)) < 0.18 &&
                textSimilarity(span.text, cluster.representativeText) >= 0.55
            }
            return cluster.kind == .disappeared ? currentHasNearby : previousHasNearby
        }
        let appeared = clusters.flatMap(\.newTexts)
        let disappeared = clusters.flatMap(\.oldTexts)
        let changed = clusters.filter { $0.kind == .changed }.flatMap(\.newTexts)
        let total = clusters.reduce(0) { $0 + max(1, $1.count) }
        let changedSpans = clusters.compactMap { cluster -> VisualTextSpan? in
            if let x = cluster.x, let y = cluster.y, let width = cluster.width, let height = cluster.height {
                return VisualTextSpan(text: cluster.representativeText, x: x, y: y, width: width, height: height)
            }
            return nil
        }
        let yValues = changedSpans.map(\.centerY)
        let span: ClosedRange<Double>? = if let low = yValues.min(), let high = yValues.max() { low...high } else { nil }
        let regionCounts = Dictionary(grouping: clusters, by: \.region).mapValues(\.count)
        let dominant = regionCounts.max { $0.value < $1.value }?.key
        let pageChurn = total >= 5 && ((span?.upperBound ?? 0) - (span?.lowerBound ?? 0) >= 0.18)
        let searchCues = Set(
            clusters.flatMap { $0.newTexts + $0.oldTexts }
                .flatMap { text in
                    let lower = TranscriptText.normalized(text).lowercased()
                    return ["google", "search", "results", "tripadvisor", "yelp", "review", "reviews", "website", "directions", "menu", "restaurant"]
                        .filter { lower.contains($0) }
                }
        )
        let searchChurn = pageChurn && searchCues.count >= 2 && total >= 5

        return OCRDeltaAnalysis(
            clusters: clusters,
            appearedTexts: appeared,
            disappearedTexts: disappeared,
            changedTexts: changed,
            totalChangeCount: total,
            changedSpan: span,
            dominantRegion: dominant,
            isSearchResultChurn: searchChurn,
            isPageChurn: pageChurn
        )
    }

    private static func makeClusters(_ candidates: [Candidate]) -> [OCRDeltaCluster] {
        var groups: [[Candidate]] = []
        for candidate in candidates.sorted(by: { center($0).y > center($1).y }) {
            let point = center(candidate)
            if let index = groups.firstIndex(where: { group in
                guard let first = group.first else { return false }
                guard first.kind == candidate.kind || first.kind == .changed || candidate.kind == .changed else { return false }
                guard spatialRegion(first) == spatialRegion(candidate) else { return false }
                let other = center(first)
                return abs(point.y - other.y) < 0.10 && abs(point.x - other.x) < 0.42
            }) {
                groups[index].append(candidate)
            } else {
                groups.append([candidate])
            }
        }

        return groups.compactMap { group in
            guard !group.isEmpty else { return nil }
            let oldTexts = group.compactMap(\.old?.text)
            let newTexts = group.compactMap(\.new?.text)
            let kind: OCRDeltaKind = if group.contains(where: { $0.kind == .changed }) { .changed } else if group.contains(where: { $0.kind == .appeared }) { .appeared } else { .disappeared }
            let representative = newTexts.first ?? oldTexts.first ?? ""
            let rects = group.flatMap { candidate in
                [candidate.old, candidate.new].compactMap { $0 }
            }
            let minX = rects.map(\.x).min()
            let minY = rects.map(\.y).min()
            let maxX = rects.map { $0.x + $0.width }.max()
            let maxY = rects.map { $0.y + $0.height }.max()
            return OCRDeltaCluster(
                kind: kind,
                region: spatialRegion(group[0]),
                oldTexts: oldTexts,
                newTexts: newTexts,
                representativeText: TranscriptText.normalized(representative),
                count: group.count,
                x: minX,
                y: minY,
                width: minX.flatMap { minX in maxX.map { $0 - minX } },
                height: minY.flatMap { minY in maxY.map { $0 - minY } },
                confidence: group.compactMap(\.confidence).min()
            )
        }
    }

    private static func isLikelyOCRNoise(_ text: String) -> Bool {
        if !TranscriptText.isPlausibleOCRText(text) { return true }
        let value = TranscriptText.normalized(text)
        guard !value.isEmpty else { return true }
        let scalars = value.unicodeScalars.filter { $0.properties.isAlphabetic || CharacterSet.decimalDigits.contains($0) }
        guard !scalars.isEmpty else { return true }
        let letters = scalars.filter { $0.properties.isAlphabetic }.count
        let digits = scalars.count - letters
        if letters == 0 && digits < 2 { return true }
        if value.count <= 3 && digits > 0 { return true }
        if digits > letters * 2 && value.count >= 5 { return true }
        let nonASCIILetters = scalars.filter { !$0.isASCII && $0.properties.isAlphabetic }.count
        let asciiLetters = letters - nonASCIILetters
        // Case-mixed ASCII OCR fragments without vowels are almost always
        // chrome/icon noise rather than meaningful interface text.
        if nonASCIILetters == 0, letters >= 3, asciiLetters == letters {
            let vowels = value.lowercased().filter { "aeiouy".contains($0) }.count
            let hasLetterDigitMix = asciiLetters > 0 && digits > 0
            let uppercaseRuns = value.range(of: #"[A-Z]{3,}"#, options: .regularExpression) != nil
            if vowels == 0 || (hasLetterDigitMix && uppercaseRuns && value.count < 12) { return true }
        }
        let symbolCount = value.filter { "|￾|•*^_=<>©®".contains($0) }.count
        if symbolCount > max(1, value.count / 8) { return true }
        return false
    }

    private static func isChromeNoise(_ span: VisualTextSpan) -> Bool {
        guard span.centerY >= 0.82 else { return false }
        return isLikelyOCRNoise(span.text)
    }

    private static func transcriptDelta(_ lhs: String, _ rhs: String) -> Int {
        let a = Array(TranscriptText.comparisonKey(lhs))
        let b = Array(TranscriptText.comparisonKey(rhs))
        if a.isEmpty || b.isEmpty { return max(a.count, b.count) }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                current[j] = min(
                    previous[j] + 1,
                    current[j - 1] + 1,
                    previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)
                )
            }
            previous = current
        }
        return previous[b.count]
    }

    private static func spatialRegion(_ candidate: Candidate) -> VisualScreenRegion {
        let span = candidate.new ?? candidate.old
        guard let span else { return .wholeScreen }
        if span.centerY > 0.90 { return .titleBar }
        let x = span.centerX
        let y = span.centerY
        let horizontal = x < 0.34 ? 0 : (x > 0.66 ? 2 : 1)
        if y > 0.56 { return [.upperLeft, .upperCenter, .upperRight][horizontal] }
        if y > 0.26 { return [.middleLeft, .middleCenter, .middleRight][horizontal] }
        return [.lowerLeft, .lowerCenter, .lowerRight][horizontal]
    }

    private static func center(_ candidate: Candidate) -> (x: Double, y: Double) {
        let span = candidate.new ?? candidate.old
        return (span?.centerX ?? 0.5, span?.centerY ?? 0.5)
    }

    private static func spatialDistance(_ lhs: VisualTextSpan, _ rhs: VisualTextSpan) -> Double {
        let dx = lhs.centerX - rhs.centerX
        let dy = lhs.centerY - rhs.centerY
        return (dx * dx + dy * dy).squareRoot()
    }

    private static func textSimilarity(_ lhs: String, _ rhs: String) -> Double {
        let a = canonical(lhs)
        let b = canonical(rhs)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        if a == b { return 1 }
        let aw = Set(a.split(separator: " ").map(String.init))
        let bw = Set(b.split(separator: " ").map(String.init))
        let union = aw.union(bw)
        guard !union.isEmpty else { return 0 }
        let jaccard = Double(aw.intersection(bw).count) / Double(union.count)
        let shorter = min(a.count, b.count)
        let longer = max(a.count, b.count)
        let lengthRatio = Double(shorter) / Double(max(1, longer))
        let commonPrefix = zip(a, b).prefix { $0 == $1 }.count
        let prefixScore = Double(commonPrefix) / Double(max(1, longer))
        let tokenPrefixScore: Double = {
            guard let at = aw.sorted().first, let bt = bw.sorted().first, !at.isEmpty, !bt.isEmpty else { return 0 }
            let common = zip(at, bt).prefix { $0 == $1 }.count
            return Double(common) / Double(max(at.count, bt.count))
        }()
        return max(
            jaccard,
            lengthRatio >= 0.72 && a.prefix(32) == b.prefix(32) ? 0.72 : 0,
            max(prefixScore, tokenPrefixScore) * 0.9
        )
    }

    private static func canonical(_ text: String) -> String {
        TranscriptText.comparisonKey(text)
    }
}
