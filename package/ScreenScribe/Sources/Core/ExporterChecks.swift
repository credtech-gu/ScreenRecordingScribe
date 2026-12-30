import Foundation

public enum ExporterChecks {
    public static func run() -> Int32 {
        var failures: [String] = []
        func check(_ condition: @autoclosure () -> Bool, _ message: String) {
            if !condition() { failures.append(message) }
        }

        let source = MediaSource(
            filename: "session-recording",
            fileExtension: "mov",
            duration: 12.4,
            width: 1440,
            height: 900,
            frameRate: 30,
            hasAudio: true
        )
        let participants = [
            Speaker(id: "participant", label: "P"),
            Speaker(id: "interviewer", label: "I")
        ]
        let utterances = [
            Utterance(start: 0.4, end: 2.2, speakerID: "participant", text: "I'll ask it to summarise the notes.", confidence: 0.91),
            Utterance(start: 2.6, end: 4.8, speakerID: "participant", text: "Then I can compare the answer.", confidence: 0.87)
        ]
        let events = [
            ScreenEvent(
                start: 1.1,
                end: 3.9,
                kind: .textAppeared,
                text: "The response begins to appear.",
                verbatimText: ["Here is a shorter version of your notes."],
                confidence: nil,
                frameFilename: "frame-1.heic",
                application: VisualApplicationContext(
                    signature: "known:chatgpt",
                    displayName: "ChatGPT",
                    windowTitle: "Notes summary",
                    confidence: 0.96
                )
            ),
            ScreenEvent(
                start: 5.0,
                end: 5.0,
                kind: .applicationFocus,
                text: "Application in focus changes from \"ChatGPT\" to \"Microsoft Word\".",
                verbatimText: ["Microsoft Word", "Interview notes.docx"],
                application: VisualApplicationContext(
                    signature: "known:microsoft word",
                    displayName: "Microsoft Word",
                    windowTitle: "Interview notes.docx",
                    confidence: 0.96
                )
            )
        ]
        let fixture = TranscriptDocument(
            source: source,
            settings: AnalysisSettings(localeIdentifier: "en-GB"),
            speakers: participants,
            utterances: utterances,
            screenEvents: events,
            notes: [EditorialNote(at: 0, kind: .method, text: "Speaker labels are provisional.")]
        )

        let browserFixture = TranscriptDocument(
            source: source,
            settings: AnalysisSettings(localeIdentifier: "en-GB"),
            speakers: participants,
            utterances: utterances,
            screenEvents: [
                ScreenEvent(
                    start: 1.0,
                    end: 3.0,
                    kind: .visualChange,
                    text: "The ChatGPT prompt is edited.",
                    verbatimText: ["so I want to find a topic"],
                    application: VisualApplicationContext(
                        signature: "known:brave",
                        displayName: "Brave",
                        browserService: "ChatGPT",
                        confidence: 0.96
                    )
                )
            ],
            notes: []
        )
        let browserEAF = ELANExporter().render(document: browserFixture)
        check(browserEAF.contains("Brave [service: ChatGPT]"), "ELAN browser and service are separable")
        check(JeffersonMondadaExporter().render(document: browserFixture).contains("Brave — ChatGPT"), "CA browser and service label")

        let screenRows = fixture.rows.filter { $0.kind == .screen }
        check(
            screenRows.allSatisfy { $0.speaker.isEmpty && $0.context != nil },
            "screen rows keep application context out of the speaker field"
        )

        let jefferson = JeffersonMondadaExporter().render(document: fixture)
        check(jefferson.contains("ChatGPT"), "Mondada application value")
        check(jefferson.contains("scr   "), "Mondada screen tier")
        check(jefferson.contains("--->") || jefferson.contains("+"), "Mondada continuation notation")
        check(jefferson.contains("summarise the notes"), "Jefferson speech")
        check(jefferson.contains("#fig.1"), "Mondada inline screenshot marker")
        check(!jefferson.contains("Extract 1"), "Jefferson has no extract heading")
        check(!jefferson.contains("Limits of this draft"), "Jefferson has no limits section")
        check(!jefferson.contains("Here is a shorter version of your notes."), "Jefferson has no OCR evidence")
        check(!jefferson.contains("#track"), "Jefferson has no data section")

        let interactionAnalysis = InteractionAnalysisExporter().render(document: fixture)
        check(interactionAnalysis.hasPrefix("# \(fixture.source.filename)"), "Jordan/Henderson titled with filename")
        check(interactionAnalysis.contains("| Time | Activity | Talk | Visible activity |"), "Jordan/Henderson parallel columns")
        check(!interactionAnalysis.contains("## Content log"), "Jordan/Henderson has no content log")
        check(!interactionAnalysis.contains("## Figures"), "Jordan/Henderson has no figures section")
        check(!interactionAnalysis.contains("## Evidence index"), "Jordan/Henderson has no evidence index")

        let screenshots = TranscriptScreenshotIndex.make(document: fixture)
        check(screenshots.count >= 1, "screenshot index finds archived stills")
        check(screenshots.first?.fileName.hasPrefix("00-00-0") == true, "screenshot names start with time")
        check(screenshots.allSatisfy { !$0.fileName.contains(" ") }, "screenshot names avoid spaces")

        let inqScribe = InqScribeExporter().render(document: fixture)
        let inqLines = inqScribe.split(separator: "\n").map(String.init)
        check(!inqLines.isEmpty, "InqScribe writes records")
        check(inqLines.allSatisfy { $0.split(separator: "\t", omittingEmptySubsequences: false).count == 4 }, "InqScribe records have four fields")
        check(inqLines.first?.hasPrefix("00:00:00.400\t") == true, "InqScribe timecodes use milliseconds")
        check(inqLines.first?.contains("\tP\t") == true, "InqScribe includes the speaker")
        check(inqLines.first?.contains("summarise the notes") == true, "InqScribe includes transcript text")

        let csv = CSVExporter().render(document: fixture)
        check(csv.contains("start_seconds,end_seconds,start_clock,activity,speech,visible_activity"), "CSV header")
        check(csv.contains("summarise the notes"), "CSV activity row")
        check(!csv.contains("context,ocr_excerpts,evidence_rows"), "CSV omits metadata columns")

        let vtt = WebVTTExporter().render(document: fixture)
        check(vtt.hasPrefix("WEBVTT"), "WebVTT header")
        check(vtt.contains("-->"), "WebVTT timestamp")
        check(vtt.contains("<v P>"), "WebVTT voice tag")

        let json = JSONExporter().render(document: fixture)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode(TranscriptDocument.self, from: Data(json.utf8)) {
            check(decoded.utterances == fixture.utterances, "JSON speech roundtrip")
            check(decoded.screenEvents == fixture.screenEvents, "JSON screen roundtrip")
        } else {
            failures.append("JSON decode")
        }

        var edited = fixture
        let rowID = "speech-\(edited.utterances[0].id.uuidString)"
        edited.applyRowEdit(id: rowID, content: "An edited sentence.", start: 1, end: 2, speaker: "P")
        check(edited.utterances[0].text == "An edited sentence.", "Edited text")
        check(edited.utterances[0].isEdited, "Edited flag")

        // Built-in deterministic visual description engine.
        let before = VisualFrameObservation(
            time: 1,
            lines: [
                VisualTextSpan(text: "ChatGPT", x: 0.4, y: 0.92, width: 0.2, height: 0.03, confidence: 0.98),
                VisualTextSpan(text: "Summarise these notes", x: 0.2, y: 0.40, width: 0.4, height: 0.03, confidence: 0.94)
            ],
            classifications: ["desktop computer"],
            changedFraction: 0.1
        )
        let after = VisualFrameObservation(
            time: 2,
            lines: [
                VisualTextSpan(text: "ChatGPT", x: 0.4, y: 0.92, width: 0.2, height: 0.03, confidence: 0.98),
                VisualTextSpan(text: "The document now has a concise summary", x: 0.2, y: 0.40, width: 0.5, height: 0.03, confidence: 0.94),
                VisualTextSpan(text: "Copy", x: 0.83, y: 0.38, width: 0.08, height: 0.03, confidence: 0.91)
            ],
            classifications: ["desktop computer", "text"],
            changedFraction: 0.25,
            changedRegion: .middleCenter
        )
        if let visual = VisualDescriptionEngine.describe(previous: before, current: after) {
            check(visual.text.contains("Text") || visual.text.contains("text"), "Visual description mentions text")
            check(visual.text.contains("concise summary") || visual.text.contains("first new line") || visual.text.contains("Text disappears"), "Visual description preserves OCR evidence")
            check(visual.verbatimText.contains("The document now has a concise summary"), "Visual description retains verbatim text")
            check(visual.kind == .textChanged || visual.kind == .scrollOrTransition || visual.kind == .textDisappeared, "Visual description classifies change")
        } else {
            failures.append("Visual description produced no event")
        }
        let emptyFallback = VisualFrameObservation(
            time: 4,
            lines: [VisualTextSpan(text: "Next slide", x: 0.8, y: 0.1, width: 0.1, height: 0.03, confidence: 0.95)],
            classifications: ["slideshow"],
            changedFraction: 0.3,
            changedRegion: .lowerRight
        )
        if let visual = VisualDescriptionEngine.describe(previous: before, current: emptyFallback) {
            check(visual.text.contains("changes") || visual.text.contains("change") || visual.text.contains("text") || visual.text.contains("screen") || visual.text.contains("Most"), "Visual fallback describes non-OCR change")
        } else {
            failures.append("Visual fallback produced no event")
        }

        // OCR delta clustering: one changed field should produce one compact
        // cluster; a replaced block of results should collapse into page churn.
        let beforeOCR = VisualFrameObservation(
            time: 0,
            lines: [
                VisualTextSpan(text: "Search", x: 0.72, y: 0.94, width: 0.1, height: 0.02),
                VisualTextSpan(text: "First restaurant result with reviews", x: 0.1, y: 0.60, width: 0.5, height: 0.03),
                VisualTextSpan(text: "Second restaurant result with menu", x: 0.1, y: 0.50, width: 0.5, height: 0.03),
                VisualTextSpan(text: "Third restaurant result", x: 0.1, y: 0.40, width: 0.5, height: 0.03)
            ]
        )
        let afterOCR = VisualFrameObservation(
            time: 2,
            lines: [
                VisualTextSpan(text: "Search", x: 0.72, y: 0.94, width: 0.1, height: 0.02),
                VisualTextSpan(text: "New restaurant result one with reviews", x: 0.1, y: 0.62, width: 0.5, height: 0.03),
                VisualTextSpan(text: "New restaurant result two and menu", x: 0.1, y: 0.52, width: 0.5, height: 0.03),
                VisualTextSpan(text: "New restaurant result three", x: 0.1, y: 0.42, width: 0.5, height: 0.03),
                VisualTextSpan(text: "New restaurant result four", x: 0.1, y: 0.32, width: 0.5, height: 0.03)
            ]
        )
        let delta = OCRDeltaAnalyzer.analyze(previous: beforeOCR, current: afterOCR)
        check(!delta.clusters.isEmpty, "OCR clustering produces clusters")
        check(delta.isSearchResultChurn || delta.isPageChurn, "OCR clustering detects result-page churn")
        if let visual = VisualDescriptionEngine.describe(previous: beforeOCR, current: afterOCR) {
            check(visual.text.contains("search") || visual.text.contains("page text"), "OCR churn has a readable action")
            check(visual.verbatimText.count <= 3, "OCR churn keeps only concise representatives")
        } else {
            failures.append("OCR churn produced no event")
        }

        // OCR quality checks must be script-agnostic and reject the specific
        // case-mixed chrome fragments produced by Windows icon OCR.
        check(TranscriptText.isPlausibleOCRText("Защищенный просмотр"), "Cyrillic OCR is valid")
        check(TranscriptText.isPlausibleOCRText("Рецензирование"), "Cyrillic menu text is valid")
        check(!TranscriptText.isPlausibleOCRText("LCbIIkS"), "mixed-case chrome noise rejected")
        check(!TranscriptText.isPlausibleOCRText("CEbIIKS"), "uppercase chrome noise rejected")
        check(!TranscriptText.isPlausibleOCRText("Tsx"), "short OCR fragment rejected")

        // OCR matching must retain non-Latin words rather than reducing them
        // to empty ASCII keys.
        let cyrillicKey = TranscriptText.comparisonKey("Защищенный просмотр")
        check(!cyrillicKey.isEmpty && cyrillicKey.contains("просмотр"), "Unicode OCR comparison key")
        let cyrillicBefore = VisualFrameObservation(time: 0, lines: [VisualTextSpan(text: "Защищенный просмотр", x: 0.1, y: 0.9, width: 0.2, height: 0.02, confidence: 0.9)])
        let cyrillicAfter = VisualFrameObservation(time: 2, lines: [VisualTextSpan(text: "Защищенный просмотр", x: 0.1, y: 0.9, width: 0.2, height: 0.02, confidence: 0.9)])
        check(OCRDeltaAnalyzer.analyze(previous: cyrillicBefore, current: cyrillicAfter).totalChangeCount == 0, "unchanged Cyrillic OCR does not churn")

        // Windows browser chrome can omit a readable brand but retain a URL.
        // The generic fallback must still identify the service/page.
        let windowsBrowserFrame = VisualFrameObservation(
            time: 5,
            lines: [
                VisualTextSpan(text: "Claude", x: 0.20, y: 0.93, width: 0.07, height: 0.012, confidence: 0.96),
                VisualTextSpan(text: "claude.ai/chat/17ab", x: 0.25, y: 0.90, width: 0.20, height: 0.012, confidence: 0.95)
            ]
        )
        if let context = ApplicationContextAnalyzer.infer(from: windowsBrowserFrame) {
            check(context.browserService == "Claude", "generic Windows browser service")
            check(context.focusLabel.contains("Web browser") && context.focusLabel.contains("Claude"), "generic Windows browser label")
        } else {
            failures.append("generic Windows browser context inference")
        }

        // Browser host and site/service are separate, analysable facts.
        let browserFrame = VisualFrameObservation(
            time: 3,
            lines: [
                VisualTextSpan(text: "Brave", x: 0.01, y: 0.97, width: 0.05, height: 0.012, confidence: 0.99),
                VisualTextSpan(text: "File", x: 0.08, y: 0.97, width: 0.03, height: 0.012, confidence: 0.99),
                VisualTextSpan(text: "ChatGPT", x: 0.12, y: 0.94, width: 0.06, height: 0.012, confidence: 0.99),
                VisualTextSpan(text: "chatgpt.com", x: 0.25, y: 0.91, width: 0.08, height: 0.012, confidence: 0.99)
            ]
        )
        if let context = ApplicationContextAnalyzer.infer(from: browserFrame) {
            check(context.displayName == "Brave", "browser foreground application")
            check(context.browserService == "ChatGPT", "browser service identification")
            check(context.focusLabel == "Brave — ChatGPT", "browser application and service label")
        } else {
            failures.append("browser context inference")
        }
        let siteChangeFrame = VisualFrameObservation(
            time: 4,
            lines: [
                VisualTextSpan(text: "Brave", x: 0.01, y: 0.97, width: 0.05, height: 0.012, confidence: 0.99),
                VisualTextSpan(text: "File", x: 0.08, y: 0.97, width: 0.03, height: 0.012, confidence: 0.99),
                VisualTextSpan(text: "Scopus - Homepage", x: 0.20, y: 0.94, width: 0.12, height: 0.012, confidence: 0.99),
                VisualTextSpan(text: "scopus.com", x: 0.35, y: 0.91, width: 0.08, height: 0.012, confidence: 0.99)
            ]
        )
        if let oldContext = ApplicationContextAnalyzer.infer(from: browserFrame),
           let newContext = ApplicationContextAnalyzer.infer(from: siteChangeFrame),
           let transition = ApplicationContextAnalyzer.transition(from: oldContext, to: newContext) {
            check(transition.contains("ChatGPT") && transition.contains("Scopus"), "browser service transition")
        } else {
            failures.append("browser service transition inference")
        }

        // Windows Office title rows provide robust app identity without a
        // readable taskbar label or macOS menu bar.
        let wordFrame = VisualFrameObservation(
            time: 6,
            lines: [
                VisualTextSpan(text: "Spara automatiskt", x: 0.10, y: 0.95, width: 0.12, height: 0.012, confidence: 0.92),
                VisualTextSpan(text: "Dokument1 - Word", x: 0.34, y: 0.95, width: 0.13, height: 0.012, confidence: 0.95),
                VisualTextSpan(text: "Arkiv", x: 0.10, y: 0.92, width: 0.04, height: 0.012, confidence: 0.92)
            ]
        )
        if let context = ApplicationContextAnalyzer.infer(from: wordFrame) {
            check(context.displayName == "Microsoft Word", "Windows Office title inference")
            check(context.windowTitle == "Dokument1 - Word", "Windows Office window title")
        } else {
            failures.append("Windows Office context inference")
        }

        // Windows Office titles can contain a one-character OCR error in the
        // long product token while still ending in "word".
        let noisyWordFrame = VisualFrameObservation(
            time: 7,
            lines: [
                VisualTextSpan(
                    text: "Workshop instructions - Microsot word",
                    x: 0.30,
                    y: 0.95,
                    width: 0.35,
                    height: 0.012,
                    confidence: 0.93
                )
            ]
        )
        if let context = ApplicationContextAnalyzer.infer(from: noisyWordFrame) {
            check(context.displayName == "Microsoft Word", "Noisy Windows Office title suffix inference")
        } else {
            failures.append("Noisy Windows Office title inference")
        }

        // ELAN structural checks
        let eaf = ELANExporter().render(document: fixture)
        check(eaf.contains("FORMAT=\"3.0\""), "ELAN format version")
        check(eaf.contains("VERSION=\"3.0\""), "ELAN schema version")
        check(eaf.contains("<TIME_ORDER>"), "ELAN time order")
        check(eaf.contains("LINGUISTIC_TYPE_ID=\"talk\""), "ELAN talk type")
        check(eaf.contains("LINGUISTIC_TYPE_ID=\"screenConduct\""), "ELAN screen type")
        check(eaf.contains("LINGUISTIC_TYPE_ID=\"ocr\""), "ELAN OCR type")
        check(eaf.contains("LINGUISTIC_TYPE_ID=\"applicationFocus\""), "ELAN application type")
        check(eaf.contains("TIER_ID=\"P@talk\""), "ELAN participant tier")
        check(eaf.contains("TIER_ID=\"screen@conduct\""), "ELAN conduct tier")
        check(eaf.contains("TIER_ID=\"context@application\""), "ELAN application tier")
        check(eaf.contains("ChatGPT — Notes summary"), "ELAN application evidence")
        check(eaf.contains("ALIGNABLE_ANNOTATION"), "ELAN alignable annotations")
        check(eaf.contains("response begins to appear"), "ELAN conduct content")
        check(eaf.contains("Here is a shorter version of your notes."), "ELAN OCR content")
        check(eaf.contains("STEREOTYPE=\"Symbolic_Association\""), "ELAN standard constraint")

        let slotIDs = regex("TIME_SLOT_ID=\"([^\"]+)\"", in: eaf)
        let usedRefs = regex("TIME_SLOT_REF[12]=\"([^\"]+)\"", in: eaf)
        check(Set(slotIDs).count == slotIDs.count, "ELAN unique time slots")
        check(usedRefs.allSatisfy { slotIDs.contains($0) }, "ELAN slot references resolve")
        let annotationIDs = regex("ANNOTATION_ID=\"([^\"]+)\"", in: eaf)
        check(Set(annotationIDs).count == annotationIDs.count, "ELAN unique annotation IDs")
        let tierTypes = regex("TIER_ID=\"[^\"]+\" LINGUISTIC_TYPE_REF=\"([^\"]+)\"", in: eaf)
        let declaredTypes = regex("LINGUISTIC_TYPE_ID=\"([^\"]+)\"", in: eaf)
        check(tierTypes.allSatisfy { declaredTypes.contains($0) }, "ELAN tier types resolve")

        // Save a deterministic sample for manual inspection and XSD validation.
        let sampleDirectory = "/private/tmp/screenscribe-eaf"
        let sample = "\(sampleDirectory)/ScreenScribe-Sample.eaf"
        let xsd = "\(sampleDirectory)/EAFv3.0.xsd"
        do {
            try FileManager.default.createDirectory(
                atPath: sampleDirectory,
                withIntermediateDirectories: true
            )
            try eaf.write(toFile: sample, atomically: true, encoding: .utf8)
            if FileManager.default.fileExists(atPath: xsd) {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/xmllint")
                process.arguments = ["--noout", "--schema", xsd, sample]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                try process.run()
                process.waitUntilExit()
                check(process.terminationStatus == 0, "ELAN XSD validation")
            } else {
                print("ExporterChecks: EAF 3.0 XSD not present at \(xsd); structural checks only.")
            }
        } catch {
            failures.append("ELAN sample validation: \(error.localizedDescription)")
        }

        if failures.isEmpty {
            print("ExporterChecks: PASS")
            return 0
        }
        print("ExporterChecks: FAIL")
        for failure in failures { print("- \(failure)") }
        return 1
    }

    private static func regex(_ pattern: String, in text: String) -> [String] {
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return expression.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
            ns.substring(with: $0.range(at: 1))
        }
    }
}
