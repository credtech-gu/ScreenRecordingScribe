import Foundation

public enum TranscriptFormat: String, CaseIterable, Identifiable, Codable, Sendable {
    case jordanHendersonWord
    case jordanHendersonLatex
    case jeffersonMondadaWord
    case jeffersonMondadaLatex
    case elan
    case csv
    case inqScribe
    case plainText

    public var id: String { rawValue }

    public var isWord: Bool {
        self == .jordanHendersonWord || self == .jeffersonMondadaWord
    }

    public var isLaTeX: Bool {
        self == .jordanHendersonLatex || self == .jeffersonMondadaLatex
    }

    public var title: String {
        switch self {
        case .jordanHendersonWord: "Jordan/Henderson Word"
        case .jordanHendersonLatex: "Jordan/Henderson LaTeX"
        case .jeffersonMondadaWord: "Jefferson/Mondada Word"
        case .jeffersonMondadaLatex: "Jefferson/Mondada LaTeX"
        case .elan: "ELAN"
        case .csv: "Spreadsheet"
        case .inqScribe: "InqScribe"
        case .plainText: "Simple transcript"
        }
    }

    public var exportButtonTitle: String {
        switch self {
        case .jordanHendersonWord, .jeffersonMondadaWord: "Word"
        case .jordanHendersonLatex, .jeffersonMondadaLatex: "LaTeX"
        case .elan: "EAF"
        case .inqScribe, .plainText: "TXT"
        case .csv: "CSV"
        }
    }

    public var fileExtension: String {
        switch self {
        case .jordanHendersonWord, .jeffersonMondadaWord: "docx"
        case .jordanHendersonLatex, .jeffersonMondadaLatex: "tex"
        case .elan: "eaf"
        case .csv: "csv"
        case .inqScribe: "txt"
        case .plainText: "txt"
        }
    }

    public var filenameSuffix: String {
        switch self {
        case .jordanHendersonWord, .jordanHendersonLatex: ".jordan-henderson"
        case .jeffersonMondadaWord, .jeffersonMondadaLatex: ".jefferson"
        case .elan: ".elan"
        case .inqScribe: ".inqscribe"
        case .csv, .plainText: ""
        }
    }

    public var explanation: String {
        switch self {
        case .jordanHendersonWord:
            "Timed parallel transcript as a Word document, titled with the recording name."
        case .jordanHendersonLatex:
            "Timed parallel transcript as LaTeX source, titled with the recording name."
        case .jeffersonMondadaWord:
            "Fixed-column Jefferson/Mondada transcript as a Word document, titled with the recording name."
        case .jeffersonMondadaLatex:
            "Fixed-column Jefferson/Mondada transcript as LaTeX source, titled with the recording name."
        case .elan:
            "ELAN EAF 3.0 tiers for annotation and CAQDAS-style coding."
        case .csv:
            "One row per activity turn with talk and visible activity."
        case .inqScribe:
            "Tab-delimited start, end, speaker, and transcript records for InqScribe. Import at 1000 fps (milliseconds)."
        case .plainText:
            "Plain timed transcript, titled with the recording name."
        }
    }

    public var systemImage: String {
        switch self {
        case .jordanHendersonWord, .jeffersonMondadaWord: "doc.richtext"
        case .jordanHendersonLatex, .jeffersonMondadaLatex: "function"
        case .elan: "square.stack.3d.up"
        case .csv: "tablecells"
        case .inqScribe: "captions.bubble"
        case .plainText: "doc.plaintext"
        }
    }
}

public protocol TranscriptFormatting {
    func render(document: TranscriptDocument) -> String
}

public enum TranscriptFormatter {
    public static func render(
        document: TranscriptDocument,
        as format: TranscriptFormat,
        figureBasePath: String? = nil
    ) -> String {
        switch format {
        case .jordanHendersonWord, .jordanHendersonLatex:
            return InteractionAnalysisExporter().render(document: document)
        case .jeffersonMondadaWord, .jeffersonMondadaLatex:
            return JeffersonMondadaExporter().render(document: document)
        case .elan:
            return ELANExporter().render(document: document)
        case .csv:
            return CSVExporter().render(document: document)
        case .inqScribe:
            return InqScribeExporter().render(document: document)
        case .plainText:
            return PlainTextExporter().render(document: document)
        }
    }
}
