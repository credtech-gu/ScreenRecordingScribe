import Foundation

/// EAF 3.0 export for ELAN.
///
/// Tier design:
/// - one alignable talk tier per participant;
/// - a shared `screen@conduct` tier for generated visual descriptions;
/// - a shared `screen@ocr` tier for verbatim on-screen text;
/// - a shared `screen@stills` tier for still-level annotations;
/// - a top-level `metadata@notes` tier for analyst notes.
///
/// All tiers use independent alignable annotations, so no tier mixes
/// ALIGNABLE_ANNOTATION and REF_ANNOTATION and intervals on each tier are kept
/// non-overlapping as required by ELAN.
public struct ELANExporter: TranscriptFormatting {
    public enum MediaReference: Sendable, Equatable {
        case relative
        case absolute(URL)
    }

    private let mediaReference: MediaReference

    public init(mediaReference: MediaReference = .relative) {
        self.mediaReference = mediaReference
    }

    public func render(document: TranscriptDocument) -> String {
        let model = makeModel(document)
        return serialize(model, document: document)
    }

    // MARK: - Intermediate model

    private struct Annotation {
        var id: String
        var start: Int
        var end: Int
        var value: String
    }

    private struct Tier {
        var id: String
        var participant: String?
        var linguisticType: String
        var annotations: [Annotation]
    }

    private struct Model {
        var slots: [(id: String, value: Int)]
        var tiers: [Tier]
        var usedTypes: Set<String>
    }

    private func makeModel(_ document: TranscriptDocument) -> Model {
        var slotByTime: [Int: String] = [:]
        var slots: [(String, Int)] = []
        var annotationCounter = 0
        var tiers: [Tier] = []
        var usedTypes = Set<String>()

        func ms(_ time: Double) -> Int {
            min(Int.max, max(0, Int((time * 1_000).rounded())))
        }

        func slot(_ milliseconds: Int) -> String {
            if let existing = slotByTime[milliseconds] { return existing }
            let identifier = "ts\(slots.count + 1)"
            slots.append((identifier, milliseconds))
            slotByTime[milliseconds] = identifier
            return identifier
        }

        func annotation(start: Double, end: Double, value: String, prefix: String) -> Annotation {
            let startMS = ms(start)
            let endMS = max(startMS, ms(end))
            _ = slot(startMS)
            if endMS != startMS { _ = slot(endMS) }
            annotationCounter += 1
            return Annotation(id: "a\(annotationCounter)", start: startMS, end: endMS, value: value)
        }

        // Talk tiers: one per participant, with no temporal overlap within a tier.
        for speaker in document.speakers {
            let utterances = document.utterances
                .filter { $0.speakerID == speaker.id }
                .sorted { $0.start < $1.start }
            guard !utterances.isEmpty else { continue }
            let tierID = "\(safeID(speaker.label))@talk"
            var annotations: [Annotation] = []
            var lastEnd = -1
            for utterance in utterances {
                let start = max(ms(utterance.start), lastEnd)
                let end = max(start, ms(utterance.end))
                if end == start { continue }
                let value = jefferson(utterance)
                let a = annotation(start: Double(start) / 1_000, end: Double(end) / 1_000, value: value, prefix: "talk")
                annotations.append(a)
                lastEnd = end
            }
            if !annotations.isEmpty {
                tiers.append(Tier(id: tierID, participant: speaker.label, linguisticType: "talk", annotations: annotations))
                usedTypes.insert("talk")
            }
        }
        // Keep an unexpected speaker lane exportable even if speakers were
        // not declared in the document's speaker table.
        let declared = Set(document.speakers.map(\.id))
        let orphanSpeakers = Set(document.utterances.map(\.speakerID).filter { !declared.contains($0) })
        for speakerID in orphanSpeakers.sorted() {
            let utterances = document.utterances.filter { $0.speakerID == speakerID }.sorted { $0.start < $1.start }
            guard !utterances.isEmpty else { continue }
            var annotations: [Annotation] = []
            for utterance in utterances {
                let start = ms(utterance.start)
                let end = max(start, ms(utterance.end))
                if end == start { continue }
                annotations.append(annotation(start: Double(start) / 1_000, end: Double(end) / 1_000, value: jefferson(utterance), prefix: "orphan"))
            }
            if !annotations.isEmpty {
                tiers.append(Tier(id: "\(safeID(speakerID))@talk", participant: speakerID, linguisticType: "talk", annotations: annotations))
                usedTypes.insert("talk")
            }
        }

        // The screen tiers are deliberately shared: their annotations are
        // observations of the display rather than claims about a participant.
        var conduct: [Annotation] = []
        var applications: [Annotation] = []
        var ocr: [Annotation] = []
        var ocrEvidence: [Annotation] = []
        var stills: [Annotation] = []
        for event in document.screenEvents.sorted(by: { $0.start < $1.start }) {
            let start = ms(event.start)
            let end = max(start + 1, ms(event.end))
            if let app = event.application {
                var value = app.displayName
                if let service = app.browserService, !service.isEmpty {
                    value += " [service: \(service)]"
                }
                if let title = app.windowTitle, !title.isEmpty { value += " — \(title)" }
                applications.append(annotation(start: Double(start) / 1_000, end: Double(end) / 1_000, value: value, prefix: "app"))
                for evidence in app.evidence.prefix(12) {
                    applications.append(
                        annotation(
                            start: Double(start) / 1_000,
                            end: Double(end) / 1_000,
                            value: "evidence: \(evidence)",
                            prefix: "app-evidence"
                        )
                    )
                }
            }
            let description = event.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !description.isEmpty {
                conduct.append(annotation(start: Double(start) / 1_000, end: Double(end) / 1_000, value: description, prefix: "scr"))
            }
            let concise = event.ocrClusters?.prefix(4).map(\.representativeText).filter { !$0.isEmpty } ?? []
            for text in (concise.isEmpty ? Array(event.verbatimText.prefix(4)) : Array(concise)) {
                let value = TranscriptText.normalized(text)
                guard !value.isEmpty else { continue }
                let bounded = value.count > 500 ? String(value.prefix(499)) + "…" : value
                ocr.append(annotation(start: Double(start) / 1_000, end: Double(end) / 1_000, value: bounded, prefix: "ocr"))
            }
            for text in event.ocrEvidence ?? event.verbatimText {
                let value = TranscriptText.normalized(text)
                guard !value.isEmpty else { continue }
                ocrEvidence.append(
                    annotation(
                        start: Double(start) / 1_000,
                        end: Double(end) / 1_000,
                        value: value,
                        prefix: "evidence"
                    )
                )
            }
            if event.frameFilename != nil {
                let still = [event.text, event.verbatimText.joined(separator: " / ")]
                    .filter { !$0.isEmpty }
                    .joined(separator: " — ")
                stills.append(annotation(start: Double(start) / 1_000, end: Double(start) / 1_000 + 0.001, value: still.isEmpty ? "ScreenRecordingScribe still" : still, prefix: "still"))
            }
        }
        if !applications.isEmpty {
            tiers.append(Tier(id: "context@application", participant: nil, linguisticType: "applicationFocus", annotations: nonOverlapping(applications)))
            usedTypes.insert("applicationFocus")
        }
        if !conduct.isEmpty {
            tiers.append(Tier(id: "screen@conduct", participant: nil, linguisticType: "screenConduct", annotations: nonOverlapping(conduct)))
            usedTypes.insert("screenConduct")
        }
        if !ocr.isEmpty {
            tiers.append(Tier(id: "screen@ocr", participant: nil, linguisticType: "ocr", annotations: nonOverlapping(ocr)))
            usedTypes.insert("ocr")
        }
        if !ocrEvidence.isEmpty {
            tiers.append(Tier(id: "screen@ocr-evidence", participant: nil, linguisticType: "ocrEvidence", annotations: nonOverlapping(ocrEvidence)))
            usedTypes.insert("ocrEvidence")
        }
        if !stills.isEmpty {
            tiers.append(Tier(id: "screen@stills", participant: nil, linguisticType: "stills", annotations: stills))
            usedTypes.insert("stills")
        }
        if !document.notes.isEmpty {
            let values = document.notes.sorted { $0.at < $1.at }.map { note in
                annotation(start: note.at, end: note.at + 0.001, value: "\(note.kind.rawValue): \(note.text)", prefix: "note")
            }
            tiers.append(Tier(id: "metadata@analyst-notes", participant: nil, linguisticType: "notes", annotations: values))
            usedTypes.insert("notes")
        }

        return Model(slots: slots, tiers: tiers, usedTypes: usedTypes)
    }

    /// ELAN requires that alignable annotations on the same tier not overlap.
    /// Screen events can legitimately overlap in ScreenScribe; for EAF they are
    /// sliced into adjacent non-overlapping intervals while preserving text.
    private func nonOverlapping(_ annotations: [Annotation]) -> [Annotation] {
        var result: [Annotation] = []
        for annotation in annotations.sorted(by: { $0.start < $1.start }) {
            if let last = result.last, annotation.start < last.end {
                let clippedStart = last.end
                if annotation.end > clippedStart {
                    result.append(
                        Annotation(
                            id: annotation.id,
                            start: clippedStart,
                            end: annotation.end,
                            value: annotation.value
                        )
                    )
                }
            } else {
                result.append(annotation)
            }
        }
        return result
    }

    private func jefferson(_ utterance: Utterance) -> String {
        let text = TranscriptText.normalized(utterance.text)
        guard !text.isEmpty else { return "[...]" }
        return utterance.confidence.map { $0 < 0.72 ? "(\(text))" : text } ?? text
    }

    // MARK: - XML serialization

    private func serialize(_ model: Model, document: TranscriptDocument) -> String {
        var output: [String] = []
        output.append("<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
        output.append(
            "<ANNOTATION_DOCUMENT AUTHOR=\"ScreenRecordingScribe\" DATE=\"\(xml(document.createdAt.ISO8601Format()))\" FORMAT=\"3.0\" VERSION=\"3.0\" xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\" xsi:noNamespaceSchemaLocation=\"http://www.mpi.nl/tools/elan/EAFv3.0.xsd\">"
        )
        output.append("  <HEADER TIME_UNITS=\"milliseconds\">")
        let relativeMedia = "\(document.source.filename).\(document.source.fileExtension)"
        let mediaURL: String
        switch mediaReference {
        case .relative:
            mediaURL = relativeMedia
        case .absolute(let url):
            mediaURL = url.absoluteString
        }
        output.append("    <MEDIA_DESCRIPTOR MEDIA_URL=\"\(xml(mediaURL))\" RELATIVE_MEDIA_URL=\"\(xml(mediaURL))\" MIME_TYPE=\"\(mimeType(document.source.fileExtension))\"/>")
        output.append("    <PROPERTY NAME=\"screenScribe.schemaVersion\">\(document.schemaVersion)</PROPERTY>")
        output.append("    <PROPERTY NAME=\"screenScribe.durationMs\">\(Int((document.duration * 1_000).rounded()))</PROPERTY>")
        output.append("    <PROPERTY NAME=\"screenScribe.locale\">\(xml(document.settings.localeIdentifier))</PROPERTY>")
        output.append("    <PROPERTY NAME=\"screenScribe.samplingInterval\">\(xml(String(format: "%.3f", document.settings.screenSamplingInterval)))</PROPERTY>")
        output.append("    <PROPERTY NAME=\"screenScribe.descriptionSource\">deterministic</PROPERTY>")
        output.append("  </HEADER>")

        output.append("  <TIME_ORDER>")
        for slot in model.slots.sorted(by: { $0.value == $1.value ? $0.id < $1.id : $0.value < $1.value }) {
            output.append("    <TIME_SLOT TIME_SLOT_ID=\"\(slot.id)\" TIME_VALUE=\"\(slot.value)\"/>")
        }
        output.append("  </TIME_ORDER>")

        for tier in model.tiers.sorted(by: { $0.id < $1.id }) {
            var attributes = "TIER_ID=\"\(xml(tier.id))\" LINGUISTIC_TYPE_REF=\"\(xml(tier.linguisticType))\""
            if let participant = tier.participant {
                attributes += " PARTICIPANT=\"\(xml(participant))\""
            }
            output.append("  <TIER \(attributes)>")
            for annotation in tier.annotations {
                let startSlot = model.slots.first { $0.value == annotation.start }?.id ?? "ts1"
                let endSlot = model.slots.first { $0.value == annotation.end }?.id ?? startSlot
                output.append("    <ANNOTATION>")
                output.append("      <ALIGNABLE_ANNOTATION ANNOTATION_ID=\"\(annotation.id)\" TIME_SLOT_REF1=\"\(startSlot)\" TIME_SLOT_REF2=\"\(endSlot)\">")
                output.append("        <ANNOTATION_VALUE>\(xml(annotation.value))</ANNOTATION_VALUE>")
                output.append("      </ALIGNABLE_ANNOTATION>")
                output.append("    </ANNOTATION>")
            }
            output.append("  </TIER>")
        }

        output.append("  <LINGUISTIC_TYPE LINGUISTIC_TYPE_ID=\"talk\" TIME_ALIGNABLE=\"true\" GRAPHIC_REFERENCES=\"false\"/>")
        output.append("  <LINGUISTIC_TYPE LINGUISTIC_TYPE_ID=\"applicationFocus\" TIME_ALIGNABLE=\"true\" GRAPHIC_REFERENCES=\"false\"/>")
        output.append("  <LINGUISTIC_TYPE LINGUISTIC_TYPE_ID=\"screenConduct\" TIME_ALIGNABLE=\"true\" GRAPHIC_REFERENCES=\"false\"/>")
        output.append("  <LINGUISTIC_TYPE LINGUISTIC_TYPE_ID=\"ocr\" TIME_ALIGNABLE=\"true\" GRAPHIC_REFERENCES=\"false\"/>")
        output.append("  <LINGUISTIC_TYPE LINGUISTIC_TYPE_ID=\"ocrEvidence\" TIME_ALIGNABLE=\"true\" GRAPHIC_REFERENCES=\"false\"/>")
        output.append("  <LINGUISTIC_TYPE LINGUISTIC_TYPE_ID=\"stills\" TIME_ALIGNABLE=\"true\" GRAPHIC_REFERENCES=\"false\"/>")
        output.append("  <LINGUISTIC_TYPE LINGUISTIC_TYPE_ID=\"notes\" TIME_ALIGNABLE=\"true\" GRAPHIC_REFERENCES=\"false\"/>")

        output.append("  <CONSTRAINT STEREOTYPE=\"Time_Subdivision\" DESCRIPTION=\"Time subdivision of parent annotation's time interval, no time gaps allowed within this interval\"/>")
        output.append("  <CONSTRAINT STEREOTYPE=\"Symbolic_Subdivision\" DESCRIPTION=\"Symbolic subdivision of a parent annotation. Annotations referring to the same parent are ordered\"/>")
        output.append("  <CONSTRAINT STEREOTYPE=\"Symbolic_Association\" DESCRIPTION=\"1-1 association with a parent annotation\"/>")
        output.append("  <CONSTRAINT STEREOTYPE=\"Included_In\" DESCRIPTION=\"Time alignable annotations within the parent annotation's time interval, gaps are allowed\"/>")
        output.append("</ANNOTATION_DOCUMENT>")
        return output.joined(separator: "\n") + "\n"
    }

    private func mimeType(_ extension: String) -> String {
        switch `extension`.lowercased() {
        case "mov": "video/quicktime"
        case "mp4", "m4v": "video/mp4"
        case "webm": "video/webm"
        case "mkv": "video/x-matroska"
        default: "application/octet-stream"
        }
    }

    private func safeID(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._"))
        let filtered = value.unicodeScalars.map { allowed.contains($0) ? Character(String($0)) : "_" }
        let result = String(filtered).trimmingCharacters(in: CharacterSet(charactersIn: "._-"))
        return result.isEmpty ? "speaker" : result
    }

    private func xml(_ value: String) -> String {
        return TranscriptText.xmlCompatible(value)
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
