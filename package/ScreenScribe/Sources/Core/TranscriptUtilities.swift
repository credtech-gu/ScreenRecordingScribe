import Foundation

extension Double {
    public var clampedToNonnegative: Double { max(0, self) }

    public var transcriptClock: String {
        let totalMilliseconds = Int((clampedToNonnegative * 1_000).rounded())
        let milliseconds = totalMilliseconds % 1_000
        let seconds = (totalMilliseconds / 1_000) % 60
        let minutes = (totalMilliseconds / 60_000) % 60
        let hours = totalMilliseconds / 3_600_000
        return String(format: "%02d:%02d:%02d.%03d", hours, minutes, seconds, milliseconds)
    }

    public var shortClock: String {
        let totalSeconds = Int(clampedToNonnegative.rounded(.down))
        return String(format: "%02d:%02d", totalSeconds / 60, totalSeconds % 60)
    }
}

public enum TranscriptText {
    public static func normalized(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Conservative display-quality check for OCR evidence. Full OCR remains
    /// in JSON/ELAN; this only prevents likely icon/chrome hallucinations from
    /// being quoted as substantive on-screen text.
    public static func isPlausibleOCRText(_ text: String) -> Bool {
        let value = normalized(text)
        guard value.count >= 3, value.count <= 500 else { return false }
        let letters = value.filter(\.isLetter)
        let digits = value.filter(\.isNumber)
        guard letters.count + digits.count >= 3 else { return false }
        if letters.isEmpty { return digits.count >= 2 }
        let lower = value.lowercased()
        let lowerVowels = lower.filter { "aeiouyåäöеёуыаоэяию".contains($0) }.count
        if letters.count >= 3 && lowerVowels == 0 { return false }
        if value.count <= 5 && !digits.isEmpty { return false }
        let punctuation = value.filter { "|￾•*^_=<>©®".contains($0) }.count
        if punctuation > max(1, value.count / 10) { return false }

        if !value.contains(" ") && letters.count >= 5 && value != lower {
            let whitelist: Set<String> = [
                "ChatGPT", "OpenAI", "DeepSeek", "PowerPoint", "SharePoint", "OneDrive",
                "YouTube", "GitHub", "LinkedIn", "iPhone", "iPad", "iCloud", "macOS",
                "iOS", "JavaScript", "TypeScript"
            ]
            if !whitelist.contains(value) {
                let uppercaseRuns = value.matches(of: /[A-Z]{2,}/).count
                let ratio = Double(lowerVowels) / Double(max(1, letters.count))
                if uppercaseRuns >= 2 || ratio < 0.25 { return false }
            }
        }
        return true
    }

    public static func quoted(_ text: String) -> String {
        "“\(normalized(text))”"
    }

    /// Canonical comparison form for OCR matching. It preserves letters and
    /// numbers in every script; stripping to ASCII made Russian, Greek, and
    /// other non-Latin text unmatchable across frames.
    public static func comparisonKey(_ text: String) -> String {
        normalized(text)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .unicodeScalars
            .map { scalar -> Character in
                CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
            }
            .reduce(into: "") { result, character in
                if character == " " {
                    if result.last != " " { result.append(character) }
                } else {
                    result.append(character)
                }
            }
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func xmlCompatible(_ text: String) -> String {
        String(text.unicodeScalars.filter { scalar in
            scalar.value == 0x09 || scalar.value == 0x0A || scalar.value == 0x0D ||
            (0x20...0xD7FF).contains(scalar.value) ||
            (0xE000...0xFFFD).contains(scalar.value) ||
            (0x10000...0x10FFFF).contains(scalar.value)
        }.map(Character.init))
    }

    public static func escapeMarkdown(_ text: String) -> String {
        text.replacingOccurrences(of: "|", with: "\\|")
    }

    public static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    public static func csvField(_ value: String) -> String {
        "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
    }
}

public struct TimelineItem: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case speech
        case screen
    }

    public var id: String
    public var kind: Kind
    public var start: Double
    public var end: Double
    public var speakerID: String?
}

public enum TranscriptTimeline {
    public static func items(for document: TranscriptDocument) -> [TimelineItem] {
        let speech = document.utterances.map {
            TimelineItem(id: $0.id.uuidString, kind: .speech, start: $0.start, end: $0.end, speakerID: $0.speakerID)
        }
        let screen = document.screenEvents.map {
            TimelineItem(id: $0.id.uuidString, kind: .screen, start: $0.start, end: $0.end, speakerID: nil)
        }
        return (speech + screen).sorted {
            if abs($0.start - $1.start) > 0.001 { return $0.start < $1.start }
            if $0.kind != $1.kind { return $0.kind == .speech }
            return $0.end < $1.end
        }
    }
}

public enum TranscriptEditing {
    public static func apply(_ edit: TranscriptEdit, to document: inout TranscriptDocument) {
        if let id = edit.utteranceID,
           let index = document.utterances.firstIndex(where: { $0.id == id }) {
            document.utterances[index].text = edit.text
            if let start = edit.start { document.utterances[index].start = max(0, start) }
            if let end = edit.end { document.utterances[index].end = max(document.utterances[index].start, end) }
            if let speakerID = edit.speakerID { document.utterances[index].speakerID = speakerID }
            document.utterances[index].isEdited = true
            sort(&document)
            return
        }

        if let id = edit.screenEventID,
           let index = document.screenEvents.firstIndex(where: { $0.id == id }) {
            document.screenEvents[index].text = edit.text
            if let start = edit.start { document.screenEvents[index].start = max(0, start) }
            if let end = edit.end { document.screenEvents[index].end = max(document.screenEvents[index].start, end) }
            document.screenEvents[index].isEdited = true
            sort(&document)
        }
    }

    public static func sort(_ document: inout TranscriptDocument) {
        document.utterances.sort { $0.start < $1.start }
        document.screenEvents.sort { $0.start < $1.start }
    }
}

extension Locale {
    /// Human-readable locale for display, without private/extension tags such
    /// as @rg=… that Apple may append to Locale.current.
    public var screenscribeDisplayName: String {
        let languageCode = language.languageCode?.identifier ?? identifier
        let language = localizedString(forLanguageCode: languageCode) ?? languageCode
        let regionCode = self.language.region?.identifier
        let region = regionCode.flatMap { code -> String? in
            let name = localizedString(forRegionCode: code)
            return name == code ? nil : name
        }
        if let region, region.caseInsensitiveCompare(language) != .orderedSame {
            return "\(language) — \(region)"
        }
        return language
    }
}
