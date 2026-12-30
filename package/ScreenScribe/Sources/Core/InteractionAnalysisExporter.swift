import Foundation

/// Jordan/Henderson transcript following Jordan and Henderson (1995,
/// Appendix A): a rough content log first, then a parallel-stream
/// representation in which talk, visible activity, and on-screen text remain
/// distinct columns rather than being collapsed into one narrative.
public struct InteractionAnalysisExporter: TranscriptFormatting {
    public init() {}

    public func render(document: TranscriptDocument) -> String {
        let turns = ActivityTurnBuilder.build(from: document)
        var lines: [String] = ["# \(document.source.filename)", ""]
        lines.append("| Time | Activity | Talk | Visible activity |")
        lines.append("|---|---|---|---|")
        for turn in turns {
            let talk = turn.speech.isEmpty ? "—" : turn.speech
            let screen = turn.summary.isEmpty ? "—" : turn.summary
            lines.append(
                "| \(cell(turn.timeRange)) | \(cell(turn.title)) | \(cell(talk)) | \(cell(screen)) |"
            )
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private func cell(_ value: String) -> String {
        TranscriptText.normalized(value)
            .replacingOccurrences(of: "|", with: "\\|")
            .replacingOccurrences(of: "\n", with: "<br>")
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()
}
