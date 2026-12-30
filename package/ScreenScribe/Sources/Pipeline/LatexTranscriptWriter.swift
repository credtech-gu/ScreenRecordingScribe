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
        let blocks = jeffersonBlocks(from: raw)
        var output = ""

        for block in blocks {
            let images = figureNumbers(in: block).compactMap { byFigure[$0] }
            output += "\\noindent\n"
            output += "\\begin{minipage}[t]{0.18\\linewidth}\n"
            for image in images {
                output += "\\includegraphics[width=\\linewidth]{\(imagePath(image, base: figureBasePath))}\\par\\smallskip\n"
            }
            output += "\\end{minipage}\\hfill\n"
            output += "\\begin{minipage}[t]{0.79\\linewidth}\n"
            output += "\\begin{verbatim}\n"
            output += block + "\n"
            output += "\\end{verbatim}\n"
            output += "\\end{minipage}\n"
            output += "\\par\\bigskip\n"
        }
        return output
    }

    private func jeffersonBlocks(from rendered: String) -> [String] {
        var blocks: [String] = []
        var current: [String] = []
        for line in rendered.split(separator: "\n", omittingEmptySubsequences: false) {
            let text = String(line)
            if Self.isJeffersonHeader(text) {
                if !current.isEmpty {
                    blocks.append(current.joined(separator: "\n"))
                    current.removeAll(keepingCapacity: true)
                }
                current.append(text)
            } else if !current.isEmpty {
                current.append(text)
            } else if !text.trimmingCharacters(in: .whitespaces).isEmpty {
                current.append(text)
            }
        }
        if !current.isEmpty {
            blocks.append(current.joined(separator: "\n"))
        }
        return blocks.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private static func isJeffersonHeader(_ line: String) -> Bool {
        let trimmed = line.drop(while: { $0 == " " })
        let parts = trimmed.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return false }
        return parts[0].contains(":") && parts[0].contains(".") && Int(parts[1]) != nil
    }

    private static let figureExpression = try? NSRegularExpression(pattern: #"#fig\.(\d+)"#)

    private func figureNumbers(in block: String) -> [Int] {
        guard let expression = Self.figureExpression else { return [] }
        let ns = block as NSString
        return Array(Set(
            expression.matches(in: block, range: NSRange(location: 0, length: ns.length)).compactMap {
                Int(ns.substring(with: $0.range(at: 1)))
            }
        )).sorted()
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
