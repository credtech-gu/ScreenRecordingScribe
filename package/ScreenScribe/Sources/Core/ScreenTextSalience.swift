import Foundation

/// Shared salience policy for OCR excerpts shown in activity summaries and the
/// Jefferson/Mondada transcript. Full OCR remains in JSON/ELAN; this only picks
/// the few on-screen strings worth displaying.
public enum ScreenTextSalience {
    public static func select(from texts: [String], limit: Int) -> [String] {
        var seen = Set<String>()
        var candidates: [String] = []
        for raw in texts {
            let text = TranscriptText.normalized(raw)
            guard TranscriptText.isPlausibleOCRText(text),
                  isSalient(text),
                  seen.insert(TranscriptText.comparisonKey(text)).inserted
            else { continue }
            candidates.append(text)
        }
        return candidates
            .sorted { score($0) > score($1) }
            .prefix(limit)
            .map { $0 }
    }

    public static func isSalient(_ text: String) -> Bool {
        let value = TranscriptText.normalized(text)
        let lower = value.lowercased()
        guard value.count >= 6 else { return false }
        if lower.contains("http") || lower.contains("www.") { return false }
        let chromeOnly: Set<String> = [
            "view", "window", "help", "profiles", "favorites", "printer",
            "canvas", "prisma", "edge", "file", "edit", "share", "settings",
            "google", "sign in", "menu"
        ]
        if chromeOnly.contains(lower) { return false }
        let letters = value.filter(\.isLetter).count
        guard letters >= 4 else { return false }
        let punctuation = value.filter { "|￾•*^_=<>©®".contains($0) }.count
        if punctuation > max(2, value.count / 6) { return false }
        return true
    }

    public static func score(_ text: String) -> Int {
        let lower = text.lowercased()
        var score = 0
        let keywords = [
            "best for", "menu", "restaurant", "directions", "all restaurants",
            "review", "address", "open", "wine", "pizza", "lunch", "dinner",
            "café", "cafe", "bar", "rating", "reservation"
        ]
        for keyword in keywords where lower.contains(keyword) { score += 5 }
        if lower.contains("http") || lower.contains("www.") { score -= 20 }
        if lower.range(of: #"\b(mon|tue|wed|thu|fri|sat|sun)\b"#, options: .regularExpression) != nil {
            score -= 8
        }
        if lower.range(of: #"\d{1,2}:\d{2}"#, options: .regularExpression) != nil {
            score -= 8
        }
        if lower.contains("google se") || lower.contains("find me a restaurant") { score -= 6 }
        if lower.contains("pavorloc") || lower.contains("medarbetarportal") ||
            lower.contains("prisma") || lower.contains("canvas") ||
            lower.contains("favorites") || lower.contains("printer") {
            score -= 10
        }
        let words = lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).count
        if words >= 3 { score += 2 }
        if text.count >= 20 { score += 1 }
        return score
    }
}
