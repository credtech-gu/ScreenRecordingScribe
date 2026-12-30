import Foundation
import ScreenScribeCore
import ScreenScribePipeline

/// Headless serial batch verifier. It uses the same `BatchQueue` transitions,
/// `BatchItemProcessor` pipeline, and `ExportService` boundary as the app so a
/// real-file run exercises the shipping batch path.
///
/// When launched through LaunchServices (so macOS TCC recognises the app
/// bundle), stdout is not attached to a terminal. A line log is written beside
/// the export root as `.batch-e2e.log` for verification.
@main
struct BatchEndToEndRunner {
    static func main() async {
        let arguments = CommandLine.arguments
        if arguments.count >= 2, arguments[1] == "--verify" {
            var failed = false
            for path in arguments.dropFirst(2) {
                do {
                    let document = try TranscriptDocumentStore.read(from: URL(fileURLWithPath: path))
                    print(
                        "VERIFY_JSON_OK \(path) duration=\(String(format: "%.1f", document.duration)) " +
                        "utterances=\(document.utterances.count) screenEvents=\(document.screenEvents.count) " +
                        "context=\(document.applicationContextSummary)"
                    )
                } catch {
                    failed = true
                    print("VERIFY_JSON_FAIL \(path): \(error.localizedDescription)")
                }
            }
            exit(failed ? 1 : 0)
        }
        if arguments.count >= 2, arguments[1] == "--state" {
            do {
                if let state = try BatchStateStore.readLast() {
                    let summary = state.queue.summary
                    print(
                        "STATE_OK batch=\(state.batchDirectory.path) queued=\(summary.queued) " +
                        "completed=\(summary.completed) failed=\(summary.failed) " +
                        "cancelled=\(summary.cancelled) policy=\(state.mediaPolicy.rawValue)"
                    )
                    exit(0)
                }
                print("STATE_NONE")
                exit(1)
            } catch {
                print("STATE_FAIL \(error.localizedDescription)")
                exit(1)
            }
        }
        if arguments.count >= 2, arguments[1] == "--activities" {
            var failed = false
            for path in arguments.dropFirst(2) {
                do {
                    let document = try TranscriptDocumentStore.read(from: URL(fileURLWithPath: path))
                    let turns = ActivityTurnBuilder.build(from: document)
                    print("ACTIVITIES_OK \(path) turns=\(turns.count)")
                    for turn in turns {
                        print(
                            "  \(turn.timeRange) kind=\(turn.kind.rawValue) title=\(turn.title) " +
                            "speech=\(turn.speech.isEmpty ? "-" : turn.speech) " +
                            "summary=\(turn.summary) rows=\(turn.sourceCount)"
                        )
                    }
                } catch {
                    failed = true
                    print("ACTIVITIES_FAIL \(path): \(error.localizedDescription)")
                }
            }
            exit(failed ? 1 : 0)
        }
        if arguments.count >= 6, arguments[1] == "--export-copy" {
            guard let format = TranscriptFormat(rawValue: arguments[2]) else {
                print("EXPORT_FAIL unknown format \(arguments[2])")
                exit(2)
            }
            do {
                let document = try TranscriptDocumentStore.read(from: URL(fileURLWithPath: arguments[4]))
                let output = try ExportService().export(
                    document: document,
                    format: format,
                    to: URL(fileURLWithPath: arguments[3], isDirectory: true),
                    resourceDirectory: URL(fileURLWithPath: arguments[5], isDirectory: true)
                )
                print("EXPORT_OK \(output.path)")
                exit(0)
            } catch {
                print("EXPORT_FAIL \(error.localizedDescription)")
                exit(1)
            }
        }
        if arguments.count >= 5, arguments[1] == "--export" {
            guard let format = TranscriptFormat(rawValue: arguments[2]) else {
                print("EXPORT_FAIL unknown format \(arguments[2])")
                exit(2)
            }
            do {
                let document = try TranscriptDocumentStore.read(from: URL(fileURLWithPath: arguments[4]))
                let figureBasePath = arguments.count >= 6 ? arguments[5] : nil
                let text = TranscriptFormatter.render(
                    document: document,
                    as: format,
                    figureBasePath: figureBasePath
                )
                try text.write(to: URL(fileURLWithPath: arguments[3]), atomically: true, encoding: .utf8)
                print("EXPORT_OK \(format.rawValue) \(arguments[3])")
                exit(0)
            } catch {
                print("EXPORT_FAIL \(error.localizedDescription)")
                exit(1)
            }
        }
        if arguments.count >= 4, arguments[1] == "--convert" {
            do {
                let output = URL(fileURLWithPath: arguments[3])
                try FileManager.default.createDirectory(
                    at: output.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                _ = try AudioConversionService().convertAudio(
                    from: URL(fileURLWithPath: arguments[2]),
                    to: output
                )
                print("CONVERT_OK \(output.path)")
                exit(0)
            } catch {
                print("CONVERT_FAIL \(error.localizedDescription)")
                exit(1)
            }
        }
        guard arguments.count >= 5 else {
            fputs(
                "Usage: ScreenScribeBatchE2E EXPORT_ROOT SAMPLING_SECONDS FORMATS [MEDIA_POLICY] FILE...\n" +
                "  FORMATS: comma-separated \(TranscriptFormat.allCases.map(\.rawValue).joined(separator: ","))\n" +
                "  MEDIA_POLICY: \(ExportMediaPolicy.allCases.map(\.rawValue).joined(separator: ","))\n",
                stderr
            )
            exit(2)
        }
        let exportRoot = URL(fileURLWithPath: arguments[1], isDirectory: true)
        let sampling = Double(arguments[2]) ?? 2.0
        let formatTokens = arguments[3]
            .split(separator: ",")
            .map { String($0).trimmingCharacters(in: .whitespaces) }
        let formats = formatTokens.compactMap(TranscriptFormat.init(rawValue:))
        guard !formats.isEmpty else {
            fputs("ERROR: no valid formats in \(arguments[3])\n", stderr)
            exit(2)
        }
        var mediaPolicy: ExportMediaPolicy = .linkSource
        var fileStart = 4
        if arguments.count > 5, let parsed = ExportMediaPolicy(rawValue: arguments[4]) {
            mediaPolicy = parsed
            fileStart = 5
        }
        let files = arguments.dropFirst(fileStart).map { URL(fileURLWithPath: $0) }
        guard !files.isEmpty else {
            fputs("ERROR: no input files\n", stderr)
            exit(2)
        }

        do {
            try FileManager.default.createDirectory(at: exportRoot, withIntermediateDirectories: true)
        } catch {
            fputs("ERROR: cannot create export root: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
        let logURL = exportRoot.appendingPathComponent(".batch-e2e.log")
        try? FileManager.default.removeItem(at: logURL)
        let log: @Sendable (String) -> Void = { message in
            print(message)
            fflush(stdout)
            guard let data = (message + "\n").data(using: .utf8) else { return }
            if FileManager.default.fileExists(atPath: logURL.path) {
                if let handle = try? FileHandle(forWritingTo: logURL) {
                    defer { try? handle.close() }
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: data)
                }
            } else {
                try? data.write(to: logURL)
            }
        }

        let settings = AnalysisSettings(
            localeIdentifier: TranscriptionLanguage.automaticIdentifier,
            screenSamplingInterval: sampling,
            ocrLevel: ProcessInfo.processInfo.environment["SCREENSCRIBE_OCR_LEVEL"] ?? "accurate",
            detectLanguageAutomatically: true,
            useImageClassification: true
        )

        let batchName = ExportNaming.batchFolderName()
        let batchFolder = ExportNaming.uniqueDirectoryName(
            baseName: batchName,
            existing: ExportNaming.existingNames(in: exportRoot)
        )
        let batchRoot = exportRoot.appendingPathComponent(batchFolder, isDirectory: true)
        let workingRoot = batchRoot.appendingPathComponent("working", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: batchRoot, withIntermediateDirectories: true)
        } catch {
            log("ERROR: cannot create batch folder: \(error.localizedDescription)")
            exit(1)
        }

        log("BATCH \(batchRoot.path)")
        log("SAMPLING \(sampling) FORMATS \(BatchFormats.normalized(Set(formats)).map(\.rawValue).joined(separator: ",")) MEDIA \(mediaPolicy.rawValue)")

        var queue = BatchQueue()
        let ids = queue.add(urls: files)
        log("QUEUED \(ids.count) files (serial)")

        let processor = BatchItemProcessor()
        while let item = queue.nextQueued() {
            guard queue.markRunning(item.id) else {
                log("ERROR: queue refused to start \(item.displayName)")
                break
            }
            log("RUN \(item.displayName)")
            let working = workingRoot.appendingPathComponent(item.id.uuidString, isDirectory: true)
            do {
                let outcome = try await processor.process(
                    url: item.sourceURL,
                    baseName: item.baseName,
                    settings: settings,
                    workingDirectory: working,
                    exportRoot: batchRoot,
                    formats: BatchFormats.normalized(Set(formats)),
                    mediaPolicy: mediaPolicy
                ) { update in
                    log("[\(Int((min(max(update.fraction, 0), 1) * 100).rounded()))%] \(update.phase.title): \(update.detail)")
                }
                queue.complete(
                    item.id,
                    documentURL: outcome.documentURL,
                    duration: outcome.duration,
                    contextSummary: outcome.contextSummary,
                    exportDirectory: outcome.exportDirectory,
                    exportedURLs: outcome.exportedURLs,
                    requestedFormats: outcome.requestedFormats,
                    failedFormats: outcome.failedFormats,
                    exportWarnings: outcome.exportWarnings
                )
                log("DONE \(item.displayName) duration=\(String(format: "%.1f", outcome.duration)) context=\(outcome.contextSummary)")
                for warning in outcome.exportWarnings {
                    log("WARN \(item.displayName): \(warning)")
                }
                log("DOC \(outcome.documentURL.path)")
                if let directory = outcome.exportDirectory {
                    log("EXPORT_DIR \(directory.path)")
                }
                for url in outcome.exportedURLs {
                    log("EXPORT \(url.lastPathComponent)")
                }
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                queue.fail(item.id, message: message)
                log("FAIL \(item.displayName): \(message)")
                // Continue with the next item, matching the app's per-item policy.
            }
        }

        let summary = queue.summary
        log(
            "SUMMARY total=\(summary.total) completed=\(summary.completed) failed=\(summary.failed) " +
            "cancelled=\(summary.cancelled) queued=\(summary.queued) running=\(summary.running)"
        )
        for item in queue.items {
            log("ITEM \(item.status.rawValue) \(item.displayName)")
        }
        let status: Int32 = summary.failed == 0 && summary.cancelled == 0 ? 0 : 1
        log("EXIT \(status)")
        exit(status)
    }
}
