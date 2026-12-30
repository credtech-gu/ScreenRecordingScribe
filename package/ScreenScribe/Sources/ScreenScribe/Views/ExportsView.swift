import SwiftUI
import ScreenScribeCore
import ScreenScribePipeline

struct ExportsView: View {
    @Bindable var session: AnalysisSession

    private var analysis: [TranscriptFormat] {
        [.elan, .inqScribe, .csv]
    }

    var body: some View {
        Group {
            if session.document != nil {
                Form {
                    Section("Formatted transcripts") {
                        Text(AppCopy.formattedTranscriptDisclaimer)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        formatGroup(
                            title: "Jordan/Henderson",
                            explanation: "Timed parallel transcript with talk, visible activity, and inline screenshots.",
                            systemImage: "rectangle.split.3x1",
                            word: .jordanHendersonWord,
                            latex: .jordanHendersonLatex
                        )
                        formatGroup(
                            title: "Jefferson/Mondada",
                            explanation: "Fixed-column conversation-analysis transcript with inline screenshots.",
                            systemImage: "text.alignleft",
                            word: .jeffersonMondadaWord,
                            latex: .jeffersonMondadaLatex
                        )
                        formatRow(.plainText)
                    }

                    Section("Analysis") {
                        ForEach(analysis) { format in
                            formatRow(format)
                        }
                    }

                    if let url = session.lastExportURL {
                        Section("Last export") {
                            LabeledValue(label: "File", value: url.path)
                            Button("Show in Finder") {
                                session.quickLookExport()
                            }
                        }
                    }
                }
                .formStyle(.grouped)
            } else {
                ContentUnavailableView(
                    "Nothing to Export",
                    systemImage: "square.and.arrow.up",
                    description: Text("Create a transcript first, then choose a format here.")
                )
            }
        }
        .navigationTitle("Export")
    }

    private func formatGroup(
        title: String,
        explanation: String,
        systemImage: String,
        word: TranscriptFormat,
        latex: TranscriptFormat
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(.tint)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout.weight(.medium))
                Text(explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(word.exportButtonTitle) {
                session.exportInteractively(as: word)
            }
            .buttonStyle(.bordered)
            Button(latex.exportButtonTitle) {
                session.exportInteractively(as: latex)
            }
            .buttonStyle(.bordered)
        }
        .padding(.vertical, 3)
    }

    private func formatRow(_ format: TranscriptFormat) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: format.systemImage)
                .foregroundStyle(.tint)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(format.title)
                    .font(.callout.weight(.medium))
                Text(format.explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(format.exportButtonTitle) {
                session.exportInteractively(as: format)
            }
            .buttonStyle(.bordered)
        }
        .padding(.vertical, 3)
    }
}
