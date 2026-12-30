import Foundation
import ScreenScribeCore

public enum LatexTranscriptStyle: Sendable {
    case jordanHenderson
    case jeffersonMondada
}

/// Writes a self-contained .tex source containing only the timed transcript.
public struct LatexTranscriptWriter: Sendable {
    public init() {}

    public func write(
        document: TranscriptDocument,
        style: LatexTranscriptStyle,
        screenshots: [ExportedScreenshot] = [],
        figureBasePath: String? = nil,
        to destination: URL
    ) throws {
        let body: String
        switch style {
        case .jordanHenderson:
            body = jordanBody(
                document: document,
                screenshots: screenshots,
                figureBasePath: figureBasePath
            )
        case .jeffersonMondada:
            body = jeffersonBody(
                document: document,
                screenshots: screenshots,
                figureBasePath: figureBasePath
            )
        }
        let source = """
        % Compile with XeLaTeX or LuaLaTeX (Unicode screen text).
        \\documentclass[11pt]{article}
        \\usepackage[a4paper,margin=2cm]{geometry}
        \\usepackage{longtable}
        \\usepackage{array}
        \\usepackage{graphicx}
        \\usepackage{iftex}
        \\ifPDFTeX
        \\usepackage[utf8]{inputenc}
        \\usepackage[T1]{fontenc}
        \\else
        \\usepackage{fontspec}
        \\fi
        \\setlength{\\parindent}{0pt}
        \\title{\(tex(document.source.filename))}
        \\date{}
        \\begin{document}
        \\maketitle
        \(body)
        \\end{document}
        """
        do {
            try source.write(to: destination, atomically: true, encoding: .utf8)
        } catch {
            throw WordExportError.writeFailed(error.localizedDescription)
        }
    }

    private func jordanBody(
        document: TranscriptDocument,
        screenshots: [ExportedScreenshot],
        figureBasePath: String?
    ) -> String {
        let turns = ActivityTurnBuilder.build(from: document)
        let byEvent = Dictionary(grouping: screenshots, by: \.eventID)
        var output = "\\begin{longtable}{p{0.13\\linewidth}p{0.20\\linewidth}p{0.33\\linewidth}p{0.26\\linewidth}}\n"
        output += "\\textbf{Time} & \\textbf{Activity} & \\textbf{Talk} & \\textbf{Visible activity} \\\\\n\\hline\n"
        for turn in turns {
            let talk = turn.speech.isEmpty ? "--" : turn.speech
            let screen = turn.summary.isEmpty ? "--" : turn.summary
            output += "\(tex(turn.timeRange)) & \(tex(turn.title)) & \(tex(talk)) & \(tex(screen))"
            let images = turn.screenEventIDs.flatMap { byEvent[$0] ?? [] }
            for image in images {
                output += "\\newline\\includegraphics[width=\\linewidth]{\(imagePath(image, base: figureBasePath))}"
            }
            output += " \\\\\n"
        }
        output += "\\end{longtable}\n"
        return output
    }

    private func jeffersonBody(
        document: TranscriptDocument,
        screenshots: [ExportedScreenshot],
        figureBasePath: String?
    ) -> String {
        let byFigure = Dictionary(uniqueKeysWithValues: screenshots.map { ($0.figureNumber, $0) })
        let raw = JeffersonMondadaExporter().render(document: document)
        var output = ""
        var chunk: [String] = []

        func flush() {
            guard !chunk.isEmpty else { return }
            output += "\\begin{verbatim}\n"
            output += chunk.joined(separator: "\n") + "\n"
            output += "\\end{verbatim}\n"
            chunk.removeAll(keepingCapacity: true)
        }

        for rawLine in raw.split(separator: "\n", omittingEmptySubsequences: false) {
            let (line, figures) = extractFigureMarkers(String(rawLine))
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed != "fig", !(trimmed.isEmpty && !figures.isEmpty) {
                chunk.append(line)
            }
            guard !figures.isEmpty else { continue }
            flush()
            for figure in figures {
                guard let image = byFigure[figure] else { continue }
                output += "\\begin{center}\n"
                output += "\\includegraphics[width=0.5\\linewidth]{\(imagePath(image, base: figureBasePath))}\n"
                output += "\\end{center}\n"
            }
        }
        flush()
        return output
    }

    private static let figureExpression = try? NSRegularExpression(pattern: #"#fig\.(\d+)"#)

    private func extractFigureMarkers(_ line: String) -> (String, [Int]) {
        guard let expression = Self.figureExpression else { return (line, []) }
        let ns = line as NSString
        let matches = expression.matches(in: line, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return (line, []) }
        let figures = matches.compactMap { Int(ns.substring(with: $0.range(at: 1))) }
        var cleaned = line
        for match in matches.reversed() {
            guard let range = Range(match.range, in: cleaned) else { continue }
            cleaned.removeSubrange(range)
        }
        return (cleaned, figures)
    }

    private func imagePath(_ image: ExportedScreenshot, base: String?) -> String {
        let folder = base ?? "screenshots"
        return "\(folder)/\(image.fileName).jpg"
    }

    private func tex(_ value: String) -> String {
        let normalized = TranscriptText.normalized(value)
        var result = ""
        result.reserveCapacity(normalized.count)
        for character in normalized {
            switch character {
            case "\\": result += "\\textbackslash{}"
            case "&": result += "\\&"
            case "%": result += "\\%"
            case "$": result += "\\$"
            case "#": result += "\\#"
            case "_": result += "\\_"
            case "{": result += "\\{"
            case "}": result += "\\}"
            case "~": result += "\\textasciitilde{}"
            case "^": result += "\\textasciicircum{}"
            default: result.append(character)
            }
        }
        return result
    }
}
