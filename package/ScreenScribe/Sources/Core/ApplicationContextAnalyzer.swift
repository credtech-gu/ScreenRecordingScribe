import Foundation

/// A conservative identity for the foreground application, inferred only from
/// visible screen evidence. No accessibility tree is required.
public struct VisualApplicationContext: Codable, Equatable, Sendable {
    public var signature: String
    public var displayName: String
    public var windowTitle: String?
    public var browserService: String?
    public var evidence: [String]
    public var confidence: Double

    public init(
        signature: String,
        displayName: String,
        windowTitle: String? = nil,
        browserService: String? = nil,
        evidence: [String] = [],
        confidence: Double
    ) {
        self.signature = signature
        self.displayName = displayName
        self.windowTitle = windowTitle
        self.browserService = browserService
        self.evidence = evidence
        self.confidence = confidence
    }

    /// Human-readable focus label. A browser remains visible as the host
    /// application while the service/page used inside it is named explicitly.
    public var focusLabel: String {
        if let browserService, !browserService.isEmpty {
            return "\(displayName) — \(browserService)"
        }
        return displayName
    }
}

/// Infers the foreground application from generic screen geometry:
/// the menu-bar strip, the top window/title strip, and stable OCR labels.
/// The known names are accelerators, not prerequisites; unknown applications
/// are represented by their stable visible menu/title signature.
public enum ApplicationContextAnalyzer {
    private struct KnownApplication {
        var name: String
        var aliases: [String]
    }

    private static let knownApplications: [KnownApplication] = [
        .init(name: "ChatGPT", aliases: ["chatgpt", "openai"]),
        .init(name: "Microsoft Teams", aliases: ["microsoft teams", "teams"]),
        .init(name: "Microsoft Word", aliases: ["microsoft word", "word"]),
        .init(name: "Microsoft PowerPoint", aliases: ["microsoft powerpoint", "powerpoint"]),
        .init(name: "Microsoft Excel", aliases: ["microsoft excel", "excel"]),
        .init(name: "Microsoft Outlook", aliases: ["microsoft outlook", "outlook"]),
        .init(name: "Safari", aliases: ["safari"]),
        .init(name: "Google Chrome", aliases: ["google chrome", "chrome"]),
        .init(name: "Microsoft Edge", aliases: ["microsoft edge", "edge"]),
        .init(name: "Firefox", aliases: ["firefox"]),
        .init(name: "Brave", aliases: ["brave", "brave browser"]),
        .init(name: "Arc", aliases: ["arc browser"]),
        .init(name: "Opera", aliases: ["opera"]),
        .init(name: "Vivaldi", aliases: ["vivaldi"]),
        .init(name: "Notes", aliases: ["notes"]),
        .init(name: "Pages", aliases: ["pages"]),
        .init(name: "Keynote", aliases: ["keynote"]),
        .init(name: "Numbers", aliases: ["numbers"]),
        .init(name: "Finder", aliases: ["finder"]),
        .init(name: "Preview", aliases: ["preview"]),
        .init(name: "Slack", aliases: ["slack"]),
        .init(name: "Zoom", aliases: ["zoom"]),
        .init(name: "Zotero", aliases: ["zotero"]),
        .init(name: "Scopus", aliases: ["scopus"]),
        .init(name: "Web of Science", aliases: ["web of science", "webofscience"]),
        .init(name: "Google Scholar", aliases: ["google scholar"]),
        .init(name: "DeepSeek", aliases: ["deepseek"]),
        .init(name: "Claude", aliases: ["claude"]),
        .init(name: "Gemini", aliases: ["gemini"]),
        .init(name: "Perplexity", aliases: ["perplexity"]),
        .init(name: "GitHub", aliases: ["github"]),
        .init(name: "Vercel", aliases: ["vercel"]),
        .init(name: "Codex", aliases: ["codex"])
    ]

    private static let browserApplications: Set<String> = [
        "safari", "google chrome", "microsoft edge", "firefox", "brave", "arc", "opera", "vivaldi"
    ]

    private static let knownWebServices: [KnownApplication] = [
        .init(name: "ChatGPT", aliases: ["chatgpt", "chat.openai.com", "chatgpt.com", "openai"]),
        .init(name: "Claude", aliases: ["claude", "claude.ai"]),
        .init(name: "Gemini", aliases: ["gemini", "gemini.google.com"]),
        .init(name: "Perplexity", aliases: ["perplexity", "perplexity.ai"]),
        .init(name: "DeepSeek", aliases: ["deepseek", "chat.deepseek.com"]),
        .init(name: "Google Search", aliases: ["google.com/search", "google search", "google"]),
        .init(name: "Google Scholar", aliases: ["scholar.google", "google scholar"]),
        .init(name: "Scopus", aliases: ["scopus", "scopus.com"]),
        .init(name: "Web of Science", aliases: ["web of science", "webofscience"]),
        .init(name: "GitHub", aliases: ["github", "github.com"]),
        .init(name: "Vercel", aliases: ["vercel", "vercel.com"]),
        .init(name: "Notion", aliases: ["notion", "notion.so"]),
        .init(name: "Miro", aliases: ["miro", "miro.com"]),
        .init(name: "Figma", aliases: ["figma", "figma.com"]),
        .init(name: "Google Slides", aliases: ["google slides", "docs.google.com/presentation", "slides.google.com"]),
        .init(name: "Google Docs", aliases: ["google docs", "docs.google.com/document"]),
        .init(name: "YouTube", aliases: ["youtube", "youtube.com"]),
        .init(name: "Zotero", aliases: ["zotero", "zotero.org"]),
        .init(name: "Zoom", aliases: ["zoom.us", "zoom workplace", "zoom meeting"]),
        .init(name: "Microsoft Teams", aliases: ["teams.microsoft.com", "microsoft teams"]),
        .init(name: "Microsoft Word", aliases: ["word.office.com", "microsoft word online", "документ microsoft word", "microsoft word"]),
        .init(name: "Outlook Web", aliases: ["outlook.office.com", "outlook.live.com", "outlook web"]),
        .init(name: "Canvas", aliases: ["canvas.instructure.com", "canvas lms"]),
        .init(name: "Moodle", aliases: ["moodle"]),
        .init(name: "Overleaf", aliases: ["overleaf.com", "overleaf"]),
        .init(name: "Wikipedia", aliases: ["wikipedia.org", "wikipedia"])
    ]

    public static func infer(from frame: VisualFrameObservation) -> VisualApplicationContext? {
        // The top and bottom chrome strips are geometric, not tied to one OS.
        // Keep both because macOS uses a top menu bar, Windows uses a bottom
        // taskbar, and mobile apps use a top header plus a bottom status area.
        let evidence = frame.lines.filter { $0.centerY >= 0.84 || $0.centerY <= 0.16 }
        guard !evidence.isEmpty else { return nil }

        let ordered = evidence.sorted {
            if abs($0.centerY - $1.centerY) > 0.012 { return $0.centerY > $1.centerY }
            return $0.centerX < $1.centerX
        }

        // A URL can identify the service on Windows even when the browser
        // product name is not visible. When the service is known, treat the
        // host as a browser rather than guessing "Ny fil" or a menu label.
        if let genericBrowser = genericBrowserContext(in: ordered) {
            return genericBrowser
        }

        // Document-title suffix is stronger evidence than nearby Save/menu
        // labels in Windows Office. This is generic title grammar, not an app-
        // specific screen-coordinate rule. A one-character OCR error in a long
        // token ("Microsot word") is tolerated inside the suffix only.
        for app in knownApplications {
            if ordered.contains(where: { line in
                line.centerY >= 0.84 &&
                    app.aliases.contains { alias in
                        titleSuffixMatches(line.text, alias: alias)
                    }
            }) {
                return makeContext(app: app, anchor: nil, lines: ordered, confidence: 0.90)
            }
        }

        // Top-left label: macOS menu bar and desktop/mobile window chrome.
        let topAnchor = ordered
            .filter { $0.centerY >= 0.92 && $0.centerX < 0.36 }
            .filter { $0.text.count >= 2 && $0.text.count <= 44 }
            .filter { !looksLikeWindowChrome($0.text) }
            .first
        if let anchor = topAnchor {
            let anchorText = TranscriptText.normalized(anchor.text)
            if let app = knownApplication(for: anchorText) {
                return makeContext(
                    app: app,
                    anchor: anchor,
                    lines: ordered,
                    confidence: 0.98
                )
            }
        }

        // Windows taskbar: the active app is usually the highlighted tile near
        // the clock at bottom-right. OCR may expose a filename/title there; use
        // it only when it looks like an application label, not a document title.
        let taskbarAnchor = ordered
            .filter { $0.centerY <= 0.16 && $0.centerX > 0.48 }
            .filter { $0.text.count >= 2 && $0.text.count <= 44 }
            .filter { !looksLikeStatusOrChrome($0.text) && !looksLikeClock($0.text) }
            .sorted { $0.centerX > $1.centerX }
            .first
        if let anchor = taskbarAnchor {
            let anchorText = TranscriptText.normalized(anchor.text)
            if let app = knownApplication(for: anchorText) {
                return makeContext(
                    app: app,
                    anchor: anchor,
                    lines: ordered,
                    confidence: 0.92
                )
            }
        }

        // Mobile app headers often place the app name on a second top row.
        for app in knownApplications {
            if bestApplicationLabel(for: app, in: ordered) != nil {
                return makeContext(
                    app: app,
                    anchor: nil,
                    lines: ordered,
                    confidence: 0.88
                )
            }
        }

        return nil
    }

    private static func makeContext(
        app: KnownApplication,
        anchor: VisualTextSpan?,
        lines: [VisualTextSpan],
        confidence: Double
    ) -> VisualApplicationContext {
        // A web service name in a URL/tab row is not a desktop app. The URL
        // path is handled by genericBrowserContext before this function.
        let suffixTitle = titleWithApplicationSuffix(app: app, in: lines)
        let titleText = suffixTitle ?? bestWindowTitle(in: lines, excluding: app.name, anchor: anchor)
        let service = browserApplications.contains(app.name.lowercased())
            ? plausibleBrowserService(inferBrowserService(in: lines, excluding: app.name))
            : nil
        return VisualApplicationContext(
            signature: "known:\(app.name.lowercased())",
            displayName: app.name,
            windowTitle: titleText,
            browserService: service,
            evidence: contextEvidence(anchor: anchor, in: lines),
            confidence: confidence
        )
    }

    private static func knownApplication(for label: String) -> KnownApplication? {
        let lower = TranscriptText.normalized(label).lowercased()
        return knownApplications.first { app in
            app.aliases.contains { alias in
                lower == alias ||
                    lower.hasPrefix(alias + " ") ||
                    lower.hasSuffix(" " + alias) ||
                    lower.contains(" — " + alias) ||
                    lower.contains(" - " + alias)
            }
        }
    }

    /// Matches an application name in a document-title suffix, allowing a
    /// single-character OCR error in long tokens. This is still generic title
    /// grammar: the alias must be the suffix after a dash, not any word on
    /// screen.
    private static func titleSuffixMatches(_ text: String, alias: String) -> Bool {
        let normalized = TranscriptText.normalized(text).lowercased()
        let aliasNormalized = TranscriptText.normalized(alias).lowercased()
        if normalized.contains(" - " + aliasNormalized) ||
            normalized.contains(" — " + aliasNormalized) ||
            normalized.hasPrefix(aliasNormalized + " - ") ||
            normalized.hasPrefix(aliasNormalized + " — ") {
            return true
        }
        let unified = normalized.replacingOccurrences(of: " — ", with: " - ")
        guard let suffix = unified.components(separatedBy: " - ").last,
              suffix != unified
        else { return false }
        let aliasTokens = tokens(aliasNormalized)
        let suffixTokens = tokens(suffix)
        guard !aliasTokens.isEmpty, suffixTokens.count >= aliasTokens.count else { return false }
        for start in 0...(suffixTokens.count - aliasTokens.count) {
            let window = Array(suffixTokens[start..<(start + aliasTokens.count)])
            if zip(window, aliasTokens).allSatisfy({ tokenMatches($0, $1) }) {
                return true
            }
        }
        return false
    }

    private static func tokens(_ value: String) -> [Substring] {
        value.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
    }

    private static func tokenMatches(_ lhs: Substring, _ rhs: Substring) -> Bool {
        if lhs == rhs { return true }
        guard lhs.count >= 5, rhs.count >= 5,
              abs(lhs.count - rhs.count) <= 1
        else { return false }
        return editDistance(lhs, rhs) <= 1
    }

    private static func editDistance(_ lhs: Substring, _ rhs: Substring) -> Int {
        let a = Array(lhs)
        let b = Array(rhs)
        var previous = Array(0...b.count)
        for (i, ca) in a.enumerated() {
            var current = [i + 1] + Array(repeating: 0, count: b.count)
            for (j, cb) in b.enumerated() {
                current[j + 1] = min(
                    previous[j + 1] + 1,
                    current[j] + 1,
                    previous[j] + (ca == cb ? 0 : 1)
                )
            }
            previous = current
        }
        return previous[b.count]
    }

    private static func bestApplicationLabel(for app: KnownApplication, in lines: [VisualTextSpan]) -> String? {
        let anchors = lines.filter { $0.centerY >= 0.92 && $0.centerX < 0.34 }
        if let anchor = anchors.first(where: { line in
            let lower = TranscriptText.normalized(line.text).lowercased()
            return app.aliases.contains { alias in
                lower == alias || lower.hasPrefix(alias + " ") || lower.hasSuffix(" " + alias)
            }
        }) {
            return TranscriptText.normalized(anchor.text)
        }
        // Mobile headers often place the app name on the second chrome row.
        // Require an exact short app label; a browser tab/page mention is not
        // evidence that the app itself owns the foreground.
        return lines.first { line in
            let lower = TranscriptText.normalized(line.text).lowercased()
            guard line.centerY >= 0.88, line.centerX < 0.42 else { return false }
            return app.aliases.contains { alias in lower == alias }
        }.map { TranscriptText.normalized($0.text) }
    }

    private static func genericBrowserContext(in lines: [VisualTextSpan]) -> VisualApplicationContext? {
        let domainPattern = #"(?i)(?:https?://)?(?:[a-z0-9-]+\.)+[a-z]{2,}(?:/[^\s]*)?"#
        let urlLines = lines.filter { line in
            line.centerY >= 0.82 && line.text.range(of: domainPattern, options: .regularExpression) != nil
        }
        guard let urlLine = urlLines.sorted(by: { $0.centerX < $1.centerX }).first else { return nil }
        let explicitAppLabel = lines.contains { line in
            guard line.centerY >= 0.92,
                  knownApplication(for: line.text) != nil else { return false }
            // A browser's own title row can contain a site name (ChatGPT);
            // only a separate, much higher left anchor is an app menu label.
            return line.centerX < 0.12 && line.centerY > urlLine.centerY + 0.02
        }
        guard !explicitAppLabel else { return nil }

        let service = inferBrowserService(in: lines, excluding: "web browser", preferredURL: urlLine.text)
        let title = browserWindowTitle(in: lines, anchor: urlLine)
        var evidence = contextEvidence(anchor: urlLine, in: lines)
        let normalizedURL = TranscriptText.normalized(urlLine.text).lowercased()
        let corroboratedService: String? = if let service,
            (normalizedURL.contains(service.lowercased()) ||
             knownWebServices.first(where: { $0.name == service })?.aliases.contains(where: { normalizedURL.contains($0) }) == true) {
            service
        } else if let service, service.count <= 32, service.split(separator: " ").count <= 4 {
            // Unknown but short service labels from the tab/title are retained
            // only when they are not generic prose (e.g. "Claude").
            service
        } else {
            nil
        }
        let filteredService: String? = if let service = corroboratedService {
            if normalizedURL.contains(service.lowercased()) ||
                knownWebServices.first(where: { $0.name == service })?.aliases.contains(where: { normalizedURL.contains($0) }) == true {
                service
            } else if isPlausibleServiceLabel(service), service.count >= 4, service.split(separator: " ").count >= 2 {
                service
            } else {
                nil
            }
        } else {
            nil
        }
        if let service = filteredService, !evidence.contains(where: { $0.localizedCaseInsensitiveContains(service) }) {
            evidence.insert("service: \(service)", at: 0)
        }
        return VisualApplicationContext(
            signature: "browser:generic",
            displayName: "Web browser",
            windowTitle: title,
            browserService: plausibleBrowserService(filteredService),
            evidence: evidence,
            confidence: 0.72
        )
    }

    /// Infers the service/page used inside a browser from the tab/title and
    /// address strip. This remains separate from foreground-app identity.
    private static func inferBrowserService(
        in lines: [VisualTextSpan],
        excluding browserName: String,
        preferredURL: String? = nil
    ) -> String? {
        let browserKey = browserName.lowercased()
        if let preferredURL {
            let lowerURL = TranscriptText.normalized(preferredURL).lowercased()
            for service in knownWebServices {
                if service.aliases.contains(where: { lowerURL.contains($0) }) {
                    return service.name
                }
            }
            let domainPattern = #"\b(?:[a-z0-9-]+\.)+[a-z]{2,}(?:/[^\s]*)?"#
            if let range = lowerURL.range(of: domainPattern, options: .regularExpression) {
                let domain = String(lowerURL[range])
                let host = domain.split(separator: "/").first.map(String.init) ?? domain
                let parts = host.split(separator: ".")
                if parts.count >= 2, let stem = parts.dropLast().last.map(String.init),
                   isPlausibleSiteStem(stem) {
                    return stem.replacingOccurrences(of: "-", with: " ").capitalized
                }
            }
        }
        let serviceBand = lines.filter { $0.centerY >= 0.82 && $0.centerY < 0.96 }
        let serviceText = serviceBand
            .sorted {
                if abs($0.centerY - $1.centerY) > 0.012 { return $0.centerY > $1.centerY }
                return $0.centerX < $1.centerX
            }
            .map { TranscriptText.normalized($0.text) }
            .filter { !$0.isEmpty && !$0.lowercased().contains(browserKey) }

        let bandCombined = serviceText.joined(separator: " | ").lowercased()
        let hasURL = serviceText.contains { $0.range(of: #"(?i)\b(?:[a-z0-9-]+\.)+[a-z]{2,}"#, options: .regularExpression) != nil }
        for service in knownWebServices {
            if service.aliases.contains(where: { alias in
                bandCombined.contains(alias) && (hasURL || service.name != "ChatGPT")
            }) {
                return service.name
            }
        }

        let domainPattern = #"\b(?:[a-z0-9-]+\.)+[a-z]{2,}(?:/[^\s]*)?"#
        for text in serviceText {
            guard let range = text.range(of: domainPattern, options: .regularExpression) else { continue }
            let domain = String(text[range])
            let host = domain.split(separator: "/").first.map(String.init) ?? domain
            let parts = host.split(separator: ".")
            guard parts.count >= 2, let stem = parts.dropLast().last.map(String.init),
                  isPlausibleSiteStem(stem) else { continue }
            return stem.replacingOccurrences(of: "-", with: " ").capitalized
        }

        // No arbitrary title fallback: when neither a known service nor a
        // host name is visible, service identity is genuinely unresolved.
        return nil
    }

    private static func isPlausibleSiteStem(_ stem: String) -> Bool {
        let value = stem.lowercased()
        guard value.count >= 2, value.count <= 40 else { return false }
        guard value.range(of: #"^[a-z0-9-]+$"#, options: .regularExpression) != nil else { return false }
        let letters = value.filter(\.isLetter).count
        let digits = value.filter(\.isNumber).count
        guard letters >= 2, letters * 2 >= value.count else { return false }
        // OCR garbage often mixes case-inconsistent ASCII letters with random
        // digits. Real host stems are mostly lowercase/word-like.
        if digits > 4 { return false }
        return true
    }

    private static func isPlausibleServiceLabel(_ text: String) -> Bool {
        let words = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        guard !words.isEmpty, words.count <= 8 else { return false }
        let letters = text.filter { $0.isLetter }.count
        guard letters >= 3 else { return false }
        let punctuation = text.filter { "|•*^_=<>©®".contains($0) }.count
        if punctuation > max(1, text.count / 12) { return false }
        let mixed = text.enumerated().filter { index, char in
            guard char.isLetter else { return false }
            let prev = text[text.index(text.startIndex, offsetBy: max(0, index - 1))]
            return char.isUppercase != prev.isUppercase && index > 0
        }.count
        return mixed <= max(3, text.count / 5)
    }

    private static func plausibleBrowserService(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = TranscriptText.normalized(value)
        guard trimmed.count >= 2, trimmed.count <= 48 else { return nil }
        let letters = trimmed.filter(\.isLetter).count
        guard letters >= 2 else { return nil }
        let digits = trimmed.filter(\.isNumber).count
        if digits > max(2, letters / 2) { return nil }
        // Reject OCR strings dominated by case-mixed fragments such as
        // LCbIIKS, CEbIIKS, Tx, and Tsx unless they are a known service.
        if knownWebServices.contains(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return trimmed
        }
        let tokens = trimmed.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        guard !tokens.isEmpty else { return nil }
        if tokens.count == 1 {
            let token = String(tokens[0])
            let lower = token.lowercased()
            let upper = token.uppercased()
            if token.count <= 3 { return nil }
            let mixedCase = token != lower && token != upper
            let vowelCount = lower.filter { "aeiouyåäöéèêáàâóòôíìîúùû".contains($0) }.count
            if mixedCase && vowelCount == 0 { return nil }
        }
        return trimmed
    }

    public static func identityKey(for context: VisualApplicationContext?) -> String? {
        guard let context else { return nil }
        let title = canonicalWindowTitle(context.windowTitle)
        return [context.displayName.lowercased(), canonicalBrowserService(context.browserService), title ?? ""]
            .joined(separator: "|")
    }

    private static func canonicalBrowserService(_ value: String?) -> String {
        TranscriptText.comparisonKey(value ?? "")
    }

    private static func canonicalWindowTitle(_ value: String?) -> String? {
        guard let value else { return nil }
        let canonical = TranscriptText.comparisonKey(value)
        guard canonical.count >= 3 else { return nil }
        return canonical
    }

    private static func contextEvidence(anchor: VisualTextSpan?, in lines: [VisualTextSpan]) -> [String] {
        let anchorY = anchor?.centerY ?? 0.94
        let relevant = lines.filter { abs($0.centerY - anchorY) <= 0.06 }
        var seen = Set<String>()
        return relevant.compactMap {
            let value = TranscriptText.normalized($0.text)
            guard !value.isEmpty, seen.insert(value).inserted else { return nil }
            return value
        }
    }

    public static func transition(from previous: VisualApplicationContext?, to current: VisualApplicationContext?) -> String? {
        guard let current else { return nil }
        guard let previous else {
            return "Application in focus: \(current.focusLabel)."
        }
        guard previous.signature != current.signature || previous.browserService != current.browserService else { return nil }
        if previous.displayName == current.displayName,
           previous.browserService != current.browserService {
            return "Browser service changes within \(current.displayName) from \(TranscriptText.quoted(previous.browserService ?? "an unidentified page")) to \(TranscriptText.quoted(current.browserService ?? "an unidentified page"))."
        }
        var value = "Application in focus changes from \(TranscriptText.quoted(previous.focusLabel)) to \(TranscriptText.quoted(current.focusLabel))."
        if let title = current.windowTitle, !title.isEmpty {
            value += " The window shows \(TranscriptText.quoted(title))."
        }
        return value
    }

    private static func looksLikeClock(_ text: String) -> Bool {
        let value = TranscriptText.normalized(text)
        return value.range(of: #"^\d{1,2}:\d{2}(?:\s*(?:AM|PM))?$"#, options: [.regularExpression, .caseInsensitive]) != nil ||
            value.range(of: #"^\d{1,2}/\d{1,2}/\d{2,4}$"#, options: .regularExpression) != nil ||
            value.range(of: #"^\d{4}-\d{1,2}-\d{1,2}$"#, options: .regularExpression) != nil
    }

    private static func looksLikeWindowChrome(_ text: String) -> Bool {
        let value = TranscriptText.normalized(text).lowercased()
        if value.range(of: #"^\d{1,2}:\d{2}$"#, options: .regularExpression) != nil { return true }
        if value.range(of: #"^(mon|tue|wed|thu|fri|sat|sun)\b"#, options: .regularExpression) != nil { return true }
        if value.range(of: #"\b\d{1,2}:\d{2}\b"#, options: .regularExpression) != nil { return true }
        let chrome: Set<String> = [
            "file", "edit", "view", "history", "favorites", "bookmarks", "profiles",
            "tab", "window", "help", "go", "back", "forward", "reload", "share",
            "search", "ask", "new", "chat", "home", "menu", "more", "settings",
            "wi-fi", "wifi", "battery", "lte", "5g", "am", "pm", "update"
        ]
        if chrome.contains(value) { return true }
        if value.hasPrefix("www.") || value.contains("http") { return true }
        return value.count < 2 || value.count > 64
    }

    private static func browserWindowTitle(in lines: [VisualTextSpan], anchor: VisualTextSpan?) -> String? {
        let anchorY = anchor?.centerY ?? 0.9
        return lines
            .filter { $0.centerY >= 0.82 && abs($0.centerY - anchorY) <= 0.08 }
            .filter { abs($0.centerX - (anchor?.centerX ?? $0.centerX)) > 0.03 }
            .sorted {
                if abs($0.centerY - $1.centerY) > 0.015 { return $0.centerY > $1.centerY }
                return $0.centerX < $1.centerX
            }
            .map { TranscriptText.normalized($0.text) }
            .first {
                let lower = $0.lowercased()
                let words = $0.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).count
                return $0.count >= 8 && $0.count <= 96 &&
                    words >= 2 &&
                    !lower.contains("http") && !lower.contains("www.") &&
                    !looksLikeStatusOrChrome($0) &&
                    !lower.contains("ny flik") &&
                    !lower.contains("new tab") &&
                    !["reload", "rela", "share", "upgrade", "search"].contains(lower)
            }
    }

    private static func titleWithApplicationSuffix(app: KnownApplication, in lines: [VisualTextSpan]) -> String? {
        lines
            .sorted { $0.centerY > $1.centerY }
            .map { TranscriptText.normalized($0.text) }
            .first { value in
                let lower = value.lowercased()
                return app.aliases.contains { alias in
                    lower.contains(" - " + alias) || lower.contains(" — " + alias)
                }
            }
    }

    private static func bestWindowTitle(
        in lines: [VisualTextSpan],
        excluding appName: String,
        anchor: VisualTextSpan?
    ) -> String? {
        let appKey = appName.lowercased()
        let anchorY = anchor?.centerY ?? 0.95
        let anchorX = anchor?.centerX ?? 0
        let sorted = lines
            .filter { $0.centerY >= 0.84 }
            .filter { line in
                // A title is normally on the application's title row, within a
                // few lines of the foreground label. Do not reach into page or
                // menu content to create a bogus application context.
                let sameTitleBand = abs(line.centerY - anchorY) <= 0.055
                let rightOfAnchor = line.centerX > anchorX + 0.035
                return sameTitleBand && rightOfAnchor
            }
            .sorted {
                if abs($0.centerY - $1.centerY) > 0.012 { return $0.centerY > $1.centerY }
                return $0.centerX < $1.centerX
            }
            .map { TranscriptText.normalized($0.text) }
            .filter {
                let lower = $0.lowercased()
                return !$0.isEmpty &&
                    $0.count <= 96 &&
                    !lower.contains(appKey) &&
                    !looksLikeStatusOrChrome($0) &&
                    !lower.hasPrefix("www.") &&
                    !lower.contains("http") &&
                    ($0.contains(" ") || $0.contains(".") || $0.contains("—") || $0.contains(":"))
            }
        return sorted.first
    }

    private static func looksLikeStatusOrChrome(_ text: String) -> Bool {
        let value = TranscriptText.normalized(text).lowercased()
        if value.range(of: #"^\d{1,2}:\d{2}$"#, options: .regularExpression) != nil { return true }
        if value.range(of: #"^(mon|tue|wed|thu|fri|sat|sun)\b"#, options: .regularExpression) != nil { return true }
        if value.range(of: #"\b\d{1,2}:\d{2}\b"#, options: .regularExpression) != nil { return true }
        if value.contains("www.") || value.contains("http") { return true }
        let chrome = [
            "file", "edit", "view", "history", "bookmarks", "profiles", "tab", "window", "help",
            "go", "back", "forward", "reload", "share", "search", "chat", "new tab"
        ]
        let words = Set(value.split(whereSeparator: { !$0.isLetter }).map(String.init))
        if !words.isDisjoint(with: chrome) { return true }
        let alphanumeric = value.filter { $0.isLetter || $0.isNumber }
        let nonLatin = alphanumeric.filter { $0.unicodeScalars.allSatisfy { !$0.isASCII } }.count
        return alphanumeric.count > 3 && nonLatin * 2 > alphanumeric.count
    }

}
