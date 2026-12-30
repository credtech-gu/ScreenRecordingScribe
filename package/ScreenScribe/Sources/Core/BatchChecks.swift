import Foundation

/// Verifier coverage for the batch state machine, naming policy, and lossless
/// persistence. Runs without the GUI or any real media.
public enum BatchChecks {
    public static func run() -> Int32 {
        var failures: [String] = []
        func check(_ condition: @autoclosure () -> Bool, _ message: String) {
            if !condition() { failures.append(message) }
        }

        let base = URL(fileURLWithPath: "/tmp/batch-checks", isDirectory: true)
        let first = base.appendingPathComponent("first.mp4")
        let second = base.appendingPathComponent("second.mp4")
        let third = base.appendingPathComponent("third.mp4")

        // Serial ordering: exactly one item may run, and `nextQueued` follows
        // insertion order.
        var queue = BatchQueue()
        let ids = queue.add(urls: [first, second, third])
        check(ids.count == 3, "batch add accepts three files")
        check(queue.summary.queued == 3, "new batch items are queued")
        check(queue.nextQueued()?.id == ids[0], "queue order is insertion order")
        check(queue.markRunning(ids[0]), "first item can start")
        check(!queue.markRunning(ids[1]), "a second item cannot run concurrently")
        queue.updateProgress(ids[0], progress: 0.4, phase: .visuals, detail: "Reading the screen.")
        check(queue.summary.running == 1 && queue.items[0].progress == 0.4, "active progress is tracked")
        queue.complete(
            ids[0],
            documentURL: base.appendingPathComponent("first/document.json"),
            duration: 12,
            contextSummary: "Microsoft Word",
            exportDirectory: base.appendingPathComponent("first", isDirectory: true),
            exportedURLs: []
        )
        check(queue.nextQueued()?.id == ids[1], "completed item yields to the next queued item")
        check(queue.summary.completed == 1, "completion is counted")

        // A per-item failure must not stop the queue.
        check(queue.markRunning(ids[1]), "second item starts after first completes")
        queue.fail(ids[1], message: "The recording could not be read.")
        check(queue.items[1].status == .failed, "failed item is marked failed")
        check(queue.nextQueued()?.id == ids[2], "queue continues after a per-item failure")
        check(queue.summary.failed == 1, "failure is counted")

        // Cancel active only: completed items and queued items survive.
        check(queue.markRunning(ids[2]), "third item starts")
        queue.cancel(ids[2])
        check(queue.items[2].status == .cancelled, "active item becomes cancelled")
        check(queue.items[0].status == .completed, "cancel-active preserves completed items")
        check(queue.summary.cancelled == 1, "cancelled is counted")

        var queueWithWaiting = queue
        queueWithWaiting.add(urls: [base.appendingPathComponent("fourth.mp4")])
        let waitingID = queueWithWaiting.items.last?.id
        queueWithWaiting.cancelAllQueued()
        if let waitingID {
            check(
                queueWithWaiting.items.first { $0.id == waitingID }?.status == .cancelled,
                "cancel entire batch cancels queued items"
            )
        }
        check(queueWithWaiting.items[0].status == .completed, "cancel entire batch preserves completed items")

        // Cancel-active alone leaves queued items queued.
        var cancelActiveQueue = BatchQueue()
        let cancelIDs = cancelActiveQueue.add(urls: [first, second, third])
        check(cancelActiveQueue.markRunning(cancelIDs[0]), "cancel-active fixture starts")
        cancelActiveQueue.cancel(cancelIDs[0])
        check(
            cancelActiveQueue.items[1].status == .queued && cancelActiveQueue.items[2].status == .queued,
            "cancel-active leaves queued items queued"
        )

        // Removal, clearing, and retry rules.
        var removalQueue = BatchQueue()
        let removalIDs = removalQueue.add(urls: [first, second])
        _ = removalQueue.markRunning(removalIDs[0])
        check(!removalQueue.remove(removalIDs[0]), "running item cannot be removed")
        check(removalQueue.clearAll() == false, "running queue cannot be cleared")
        removalQueue.fail(removalIDs[0], message: "stop")
        check(removalQueue.clearAll(), "idle queue can be cleared")
        check(removalQueue.items.isEmpty, "clear-all removes every item")

        var retryQueue = BatchQueue()
        let retryID = retryQueue.add(urls: [first])[0]
        _ = retryQueue.markRunning(retryID)
        retryQueue.fail(retryID, message: "transient")
        check(retryQueue.retry(retryID), "failed item can be retried")
        check(retryQueue.items[0].status == .queued, "retry returns item to the queue")

        var permissionQueue = BatchQueue()
        let permissionID = permissionQueue.add(urls: [first])[0]
        _ = permissionQueue.markRunning(permissionID)
        permissionQueue.fail(permissionID, message: "Speech permission is required.")
        check(permissionQueue.requeue(permissionID), "permission stop can requeue the active item")
        check(permissionQueue.items[0].status == .queued, "permission stop does not count as a failure")
        check(permissionQueue.items[0].errorMessage == nil, "requeued permission item clears the failure message")

        // Duplicate source paths are ignored; same basename in different
        // folders is accepted.
        var duplicateQueue = BatchQueue()
        _ = duplicateQueue.add(urls: [first])
        _ = duplicateQueue.add(urls: [first])
        check(duplicateQueue.items.count == 1, "duplicate source path is ignored")
        let sameBaseA = URL(fileURLWithPath: "/tmp/a/recording.mp4")
        let sameBaseB = URL(fileURLWithPath: "/tmp/b/recording.mp4")
        _ = duplicateQueue.add(urls: [sameBaseA, sameBaseB])
        check(duplicateQueue.items.count == 3, "same basename in different folders is accepted")

        // Collision-safe export names.
        check(
            ExportNaming.uniqueFilename(
                baseName: "recording",
                filenameSuffix: ".jefferson",
                fileExtension: "txt",
                existing: ["recording.jefferson.txt"]
            ) == "recording-2.jefferson.txt",
            "filename collision appends a stable suffix"
        )
        check(
            ExportNaming.uniqueFilename(
                baseName: "recording",
                filenameSuffix: ".jefferson",
                fileExtension: "txt",
                existing: ["RECORDING.JEFFERSON.TXT"]
            ) == "recording-2.jefferson.txt",
            "filename collision is case-insensitive"
        )
        check(
            ExportNaming.uniqueDirectoryName(baseName: "recording", existing: ["recording"]) == "recording-2",
            "directory collision appends a stable suffix"
        )
        check(
            ExportNaming.sanitizedFilename("Part 1. Participant (2) screen recording")
                == "Part 1. Participant (2) screen recording",
            "ordinary recording names are preserved"
        )

        // Format normalization is deterministic; no hidden extra formats.
        check(BatchFormats.normalized([]) == [.plainText], "empty format selection defaults to TXT")
        check(BatchFormats.normalized([.elan]) == [.elan], "single format is not expanded")
        let multi = BatchFormats.normalized([.jeffersonMondadaWord, .elan])
        check(multi == [.jeffersonMondadaWord, .elan], "multi-format export is deterministic")

        // Deterministic batch folder name.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let date = calendar.date(from: DateComponents(year: 2026, month: 5, day: 12, hour: 9, minute: 5)) ?? .now
        check(
            ExportNaming.batchFolderName(date: date, calendar: calendar) == "ScreenRecordingScribe Batch 2026-05-12 09-05",
            "batch folder name is deterministic"
        )

        // Silent / screen-only documents complete and survive a JSON roundtrip.
        let screenOnly = TranscriptDocument(
            source: MediaSource(
                filename: "silent-screen",
                fileExtension: "mp4",
                duration: 42,
                width: 1920,
                height: 1080,
                frameRate: 30,
                hasAudio: false
            ),
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            settings: AnalysisSettings(localeIdentifier: "en"),
            speakers: [.unknown],
            utterances: [],
            screenEvents: [
                ScreenEvent(
                    start: 1,
                    end: 3,
                    kind: .textAppeared,
                    text: "A text field appears.",
                    verbatimText: ["Search"]
                )
            ],
            notes: [
                EditorialNote(
                    at: 0,
                    kind: .warning,
                    text: "No audio track was present; this document records visual activity only."
                )
            ]
        )
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("screenscribe-batch-checks-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let documentURL = temporary.appendingPathComponent("document.json")
        do {
            try TranscriptDocumentStore.write(screenOnly, to: documentURL)
            let restored = try TranscriptDocumentStore.read(from: documentURL)
            check(restored == screenOnly, "screen-only JSON roundtrip is lossless")
            check(restored.utterances.isEmpty, "screen-only document has no speech")
            check(
                restored.applicationContextSummary == "Screen only",
                "screen-only context summary is explicit"
            )
        } catch {
            failures.append("screen-only persistence: \(error.localizedDescription)")
        }
        var silenceQueue = BatchQueue()
        let silenceID = silenceQueue.add(urls: [URL(fileURLWithPath: "/tmp/silent-screen.mp4")])[0]
        _ = silenceQueue.markRunning(silenceID)
        silenceQueue.complete(
            silenceID,
            documentURL: documentURL,
            duration: 42,
            contextSummary: screenOnly.applicationContextSummary,
            exportDirectory: nil,
            exportedURLs: []
        )
        check(silenceQueue.items[0].status == .completed, "screen-only item completes")
        check(silenceQueue.summary.failed == 0, "screen-only item is not a failure")
        check(silenceQueue.summary.overallProgress == 1, "completed queue reports full progress")

        // Export warnings and edited state are first-class item metadata.
        var warningQueue = BatchQueue()
        let warningID = warningQueue.add(urls: [first])[0]
        _ = warningQueue.markRunning(warningID)
        warningQueue.complete(
            warningID,
            documentURL: documentURL,
            duration: 12,
            contextSummary: "Microsoft Word",
            exportDirectory: temporary,
            exportedURLs: [],
            requestedFormats: [.jordanHendersonWord, .elan],
            failedFormats: [.elan],
            exportWarnings: ["EAF media link failed"]
        )
        check(warningQueue.items[0].hasExportIssues, "export warnings survive completion")
        warningQueue.markEdited(warningID)
        check(warningQueue.items[0].isEdited, "edited batch items are marked")

        // Queue/state persistence round-trip.
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            let encoded = try encoder.encode(warningQueue)
            let decoded = try decoder.decode(BatchQueue.self, from: encoded)
            check(
                decoded.items.map(\.id) == warningQueue.items.map(\.id) &&
                decoded.items.map(\.status) == warningQueue.items.map(\.status),
                "batch queue JSON roundtrip"
            )
        } catch {
            failures.append("batch queue persistence: \(error.localizedDescription)")
        }

        let stateURL = temporary.appendingPathComponent("last-batch.json")
        let state = BatchState(
            batchDirectory: temporary,
            workingRoot: temporary.appendingPathComponent("working"),
            exportRoot: temporary.appendingPathComponent("exports"),
            settings: AnalysisSettings(localeIdentifier: "en"),
            formats: [.jordanHendersonWord, .elan],
            mediaPolicy: .absoluteURL,
            queue: warningQueue
        )
        do {
            try BatchStateStore.write(state, to: stateURL)
            let restored = try BatchStateStore.read(from: stateURL)
            check(
                restored.queue.items.map(\.id) == state.queue.items.map(\.id) &&
                restored.queue.items.map(\.status) == state.queue.items.map(\.status),
                "batch state queue roundtrip"
            )
            check(restored.mediaPolicy == .absoluteURL, "batch media policy roundtrip")
        } catch {
            failures.append("batch state persistence: \(error.localizedDescription)")
        }

        var interrupted = BatchQueue()
        let interruptedID = interrupted.add(urls: [first])[0]
        _ = interrupted.markRunning(interruptedID)
        let recovered = interrupted.recoverInterruptedItems()
        check(recovered == [interruptedID], "interrupted item is reported")
        check(interrupted.items[0].status == .queued, "interrupted running item is requeued")

        check(
            ELANExporter(mediaReference: .absolute(URL(fileURLWithPath: "/tmp/silent.mp4")))
                .render(document: screenOnly)
                .contains("file:///tmp/silent.mp4"),
            "absolute ELAN media reference"
        )
        check(ExportMediaPolicy.allCases.count == 3, "three EAF media policies exist")
        check(TranscriptFormat.jeffersonMondadaWord.fileExtension == "docx", "Mondada Word export extension")
        check(TranscriptFormat.jordanHendersonWord.isWord, "Jordan/Henderson Word export flag")
        check(TranscriptFormat.inqScribe.fileExtension == "txt", "InqScribe text extension")
        check(TranscriptFormat.inqScribe.filenameSuffix == ".inqscribe", "InqScribe filename suffix")

        // Logical turns: speech chunks merge, screen events in one context merge,
        // and a context change starts a new activity turn.
        let turnDocument = TranscriptDocument(
            source: MediaSource(filename: "turns", fileExtension: "mp4", duration: 50, hasAudio: true),
            settings: AnalysisSettings(localeIdentifier: "en"),
            speakers: [Speaker.participant],
            utterances: [
                Utterance(start: 0, end: 1, speakerID: "participant", text: "Hello", confidence: 0.9),
                Utterance(start: 1.1, end: 2, speakerID: "participant", text: "world", confidence: 0.9),
                Utterance(start: 5, end: 6, speakerID: "participant", text: "Again", confidence: 0.9)
            ],
            screenEvents: [
                ScreenEvent(start: 2, end: 4, kind: .visualChange, text: "Edge shows a page.", application: VisualApplicationContext(signature: "browser:generic", displayName: "Web browser", browserService: "Edge", confidence: 0.9)),
                ScreenEvent(start: 10, end: 20, kind: .visualChange, text: "Edge page part one.", application: VisualApplicationContext(signature: "browser:generic", displayName: "Web browser", browserService: "Edge", confidence: 0.9)),
                ScreenEvent(start: 30, end: 40, kind: .visualChange, text: "Edge page part two.", application: VisualApplicationContext(signature: "browser:generic", displayName: "Web browser", browserService: "Edge", confidence: 0.9)),
                ScreenEvent(start: 45, end: 50, kind: .applicationFocus, text: "Word opens.", application: VisualApplicationContext(signature: "known:microsoft word", displayName: "Microsoft Word", confidence: 0.95))
            ],
            notes: []
        )
        let activityTurns = ActivityTurnBuilder.build(from: turnDocument)
        check(activityTurns.count >= 3, "activity builder creates readable activity turns")
        check(activityTurns.contains { $0.contexts == ["Microsoft Word"] }, "activity context change creates a turn")
        check(activityTurns.allSatisfy { $0.sourceCount > 0 }, "activity turns retain evidence rows")
        let groups = SpeechGroupingService.group(
            utterances: turnDocument.utterances,
            speakerLabels: ["participant": "P"]
        )
        check(groups.count == 2, "short speech fragments are grouped for presentation")
        check(groups.first?.text == "Hello world", "grouped speech preserves wording")

        let activityPlain = PlainTextExporter().render(document: turnDocument)
        check(activityPlain.hasPrefix("turns\n"), "plain export is titled with the recording")
        check(activityPlain.contains("Hello world"), "plain export uses grouped speech")
        check(!activityPlain.contains("NOTES"), "plain export omits notes")

        // Classifier cues: a generic Google "Ask anything" box is a search page,
        // not composition. Place details require explicit actions, and Gemini
        // composition requires a real composer cue.
        let classifierDocument = TranscriptDocument(
            source: MediaSource(filename: "classifier", fileExtension: "mp4", duration: 40, hasAudio: true),
            settings: AnalysisSettings(localeIdentifier: "en"),
            speakers: [Speaker.participant],
            utterances: [],
            screenEvents: [
                ScreenEvent(
                    start: 0, end: 6, kind: .scrollOrTransition, text: "Search results refresh.",
                    verbatimText: ["All restaurants in Lerum", "Ask anything", "Best For: pizza", "Menu Highlights: pasta"],
                    application: VisualApplicationContext(signature: "browser:generic", displayName: "Web browser", browserService: "Google Search", confidence: 0.9)
                ),
                ScreenEvent(
                    start: 10, end: 16, kind: .scrollOrTransition, text: "A search page changes.",
                    verbatimText: ["AI Mode", "Ask anything", "Google Search"],
                    application: VisualApplicationContext(signature: "browser:generic", displayName: "Web browser", browserService: "Google Search", confidence: 0.9)
                ),
                ScreenEvent(
                    start: 20, end: 26, kind: .inputActivity, text: "A prompt is active.",
                    verbatimText: ["Ask Gemini", "Send"],
                    application: VisualApplicationContext(signature: "browser:generic", displayName: "Web browser", browserService: "Gemini", confidence: 0.9)
                ),
                ScreenEvent(
                    start: 30, end: 36, kind: .scrollOrTransition, text: "Place details open.",
                    verbatimText: ["Directions", "Open • Stationsvägen 2", "Best For: pizza"],
                    application: VisualApplicationContext(signature: "browser:generic", displayName: "Web browser", browserService: "Google Search", confidence: 0.9)
                )
            ],
            notes: []
        )
        let classified = ActivityTurnBuilder.build(from: classifierDocument)
        check(classified.count == 4, "classifier fixture creates one turn per activity")
        check(classified[0].kind == .searchResults, "Google results with Ask anything stay search results")
        check(classified[1].kind == .searchResults, "AI Mode search page is not composition")
        check(classified[2].kind == .composition, "explicit Gemini composer is composition")
        check(classified[3].kind == .detailView, "place actions create a detail view")
        check(!classified[0].speech.contains("Ask anything"), "OCR cues do not leak into speech")

        if failures.isEmpty {
            print("BatchChecks: PASS")
            return 0
        }
        print("BatchChecks: FAIL")
        for failure in failures { print("- \(failure)") }
        return 1
    }
}
