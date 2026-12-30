import Foundation
import ScreenScribeCore
import ScreenScribePipeline

@main
struct EndToEndRunner {
    static func main() async {
        let arguments = CommandLine.arguments
        guard arguments.count >= 3 else {
            fputs("Usage: ScreenScribeE2E INPUT.mp4 OUTPUT_DIRECTORY [SAMPLING_SECONDS]\n", stderr)
            exit(2)
        }
        let input = URL(fileURLWithPath: arguments[1])
        let output = URL(fileURLWithPath: arguments[2], isDirectory: true)
        let sampling = arguments.count >= 4 ? (Double(arguments[3]) ?? 2.0) : 2.0
        do {
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            let working = output.appendingPathComponent("working", isDirectory: true)
            let settings = AnalysisSettings(
                localeIdentifier: TranscriptionLanguage.automaticIdentifier,
                screenSamplingInterval: sampling,
                ocrLevel: ProcessInfo.processInfo.environment["SCREENSCRIBE_OCR_LEVEL"] ?? "accurate",
                detectLanguageAutomatically: true,
                useImageClassification: true
            )
            let service = TranscriptAnalysisService()
            let document = try await service.analyse(
                url: input,
                settings: settings,
                workingDirectory: working
            ) { progress in
                print("[\(Int(progress.fraction * 100))%] \(progress.phase.title): \(progress.detail)")
                fflush(stdout)
            }

            try TranscriptDocumentStore.write(
                document,
                to: output.appendingPathComponent("document.json")
            )

            let exporter = ExportService()
            let formats: [TranscriptFormat] = [.jordanHendersonWord, .jeffersonMondadaWord, .elan, .csv, .plainText]
            for format in formats {
                let url = try exporter.export(document: document, format: format, to: output)
                print("EXPORT \(format.rawValue): \(url.path)")
            }
            print("SUMMARY duration=\(document.duration) utterances=\(document.utterances.count) speakers=\(document.speakers.count) screen_events=\(document.screenEvents.count) notes=\(document.notes.count)")
            if !document.notes.isEmpty {
                for note in document.notes {
                    print("NOTE \(note.kind.rawValue): \(note.text)")
                }
            }
        } catch {
            fputs("ERROR: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}
