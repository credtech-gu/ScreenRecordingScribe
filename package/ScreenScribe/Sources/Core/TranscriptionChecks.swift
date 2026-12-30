import Foundation

/// Verifier coverage for language mapping, memory-aware model selection,
/// diarization alignment, and model-cache cleanup. Runs without models or media.
public enum TranscriptionChecks {
    public static func run() -> Int32 {
        var failures: [String] = []
        func check(_ condition: @autoclosure () -> Bool, _ message: String) {
            if !condition() { failures.append(message) }
        }

        // Language mapping
        check(TranscriptionLanguage.languageCode(from: "") == nil, "empty identifier selects automatic detection")
        check(TranscriptionLanguage.languageCode(from: "auto") == nil, "auto selects automatic detection")
        check(TranscriptionLanguage.languageCode(from: "en-GB") == "en", "regional English reduces to en")
        check(TranscriptionLanguage.languageCode(from: "sv") == "sv", "Swedish is preserved")
        check(TranscriptionLanguage.displayName(for: "") == "Automatic (multilingual)", "automatic has a readable label")

        // Model plan
        let constrained = TranscriptionHardware(
            physicalMemoryBytes: 8_589_934_592,
            thermalStateRawValue: ProcessInfo.ThermalState.nominal.rawValue
        )
        let roomy = TranscriptionHardware(
            physicalMemoryBytes: 34_359_738_368,
            thermalStateRawValue: ProcessInfo.ThermalState.nominal.rawValue
        )
        let hot = TranscriptionHardware(
            physicalMemoryBytes: 34_359_738_368,
            thermalStateRawValue: ProcessInfo.ThermalState.serious.rawValue
        )
        let constrainedPlan = TranscriptionModelPlan.recommended(hardware: constrained)
        check(constrainedPlan.isLowMemory, "8 GB selects the quantized low-memory model")
        check(constrainedPlan.variant == TranscriptionModelPlan.fallbackVariant, "8 GB uses the small variant")
        check(!constrainedPlan.keepsBothModelsLoaded, "8 GB runs speaker and speech models sequentially")
        check(constrainedPlan.folderName == "openai_whisper-small_216MB", "folder name matches the Hub checkpoint")

        let roomyPlan = TranscriptionModelPlan.recommended(hardware: roomy)
        check(!roomyPlan.isLowMemory, "32 GB keeps the large turbo model")
        check(roomyPlan.variant == "large-v3-v20240930_turbo_632MB", "32 GB uses quantized large-v3-turbo")
        check(roomyPlan.keepsBothModelsLoaded, "32 GB may keep both models warm")

        check(TranscriptionModelPlan.recommended(hardware: hot).isLowMemory, "thermal pressure selects low-memory mode")
        check(
            !TranscriptionModelPlan.recommended(hardware: constrained, lowMemoryOverride: false).isLowMemory,
            "an explicit override can opt out of low-memory mode"
        )

        // Word/speaker alignment
        let turns = [
            DiarizedSpeakerTurn(speakerIndex: 0, start: 0, end: 5),
            DiarizedSpeakerTurn(speakerIndex: 1, start: 5, end: 10)
        ]
        let words = [
            TimedWord(text: " Hello", start: 0.2, end: 0.8, confidence: 0.9, language: "en"),
            TimedWord(text: " there", start: 1.0, end: 1.6, confidence: 0.8, language: "en"),
            TimedWord(text: " yes", start: 2.0, end: 2.5, confidence: 0.7, language: "en"),
            TimedWord(text: " okay", start: 5.2, end: 5.9, confidence: 0.9, language: "en")
        ]
        let assignment = SpeakerAlignment.assignSpeakerIndices(words: words, turns: turns)
        check(assignment == [0, 0, 0, 1], "words are assigned to the overlapping speaker turn")

        let flickerWords = [
            TimedWord(text: " a", start: 0.1, end: 0.5),
            TimedWord(text: " b", start: 1.2, end: 1.5),
            TimedWord(text: " c", start: 2.2, end: 2.6),
            TimedWord(text: " d", start: 5.5, end: 6.0)
        ]
        let flickerTurns = [
            DiarizedSpeakerTurn(speakerIndex: 0, start: 0, end: 1.1),
            DiarizedSpeakerTurn(speakerIndex: 1, start: 1.1, end: 2.0),
            DiarizedSpeakerTurn(speakerIndex: 0, start: 2.0, end: 5.0)
        ]
        let smoothed = SpeakerAlignment.assignSpeakerIndices(words: flickerWords, turns: flickerTurns)
        check(smoothed == [0, 0, 0, 0], "a one-word speaker flicker is smoothed")

        let utterances = SpeakerAlignment.buildUtterances(
            words: [
                TimedWord(text: " Hello", start: 0, end: 0.5, confidence: 0.9, language: "en"),
                TimedWord(text: " there", start: 0.4, end: 0.9, confidence: 0.7, language: "en"),
                TimedWord(text: " Hej", start: 0.95, end: 1.3, confidence: 0.8, language: "sv"),
                TimedWord(text: " again", start: 4.0, end: 4.4, confidence: 0.6, language: "en")
            ],
            turns: turns
        )
        check(utterances.count == 2, "a speaker change and a long pause split utterances")
        check(utterances[0].text == "Hello there Hej", "utterance text joins words without double spacing")
        check(abs(utterances[0].confidence! - 0.8) < 0.0001, "utterance confidence averages words")
        check(utterances[0].detectedLanguage == "en", "utterance language follows the first word")
        check(utterances[1].start == 4.0, "second utterance keeps its own timing")

        let singleLane = SpeakerAlignment.buildUtterances(
            words: [TimedWord(text: " solo", start: 1, end: 2)],
            turns: []
        )
        check(singleLane.count == 1 && singleLane[0].speakerID == Speaker.participant.id, "no turns yields one participant lane")

        let orderedSpeakers = SpeakerAlignment.speakers(for: [
            DiarizedSpeakerTurn(speakerIndex: 3, start: 8, end: 9),
            DiarizedSpeakerTurn(speakerIndex: 2, start: 0, end: 3),
            DiarizedSpeakerTurn(speakerIndex: 2, start: 3, end: 5)
        ])
        check(orderedSpeakers.map(\.label) == ["S1", "S2"], "speaker labels follow first appearance")
        check(orderedSpeakers.map(\.id) == ["speaker-2", "speaker-3"], "speaker ids stay tied to diarization ids")

        // Model-cache cleanup
        let fileManager = FileManager.default
        let cacheRoot = fileManager.temporaryDirectory
            .appendingPathComponent("screenscribe-model-checks-\(UUID().uuidString)", isDirectory: true)
        let kept = cacheRoot
            .appendingPathComponent("models/argmaxinc/whisperkit-coreml/openai_whisper-large-v3-v20240930_turbo_632MB", isDirectory: true)
        let stale = cacheRoot
            .appendingPathComponent("models/argmaxinc/whisperkit-coreml/openai_whisper-small", isDirectory: true)
        for directory in [kept, stale] {
            try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            try? Data(repeating: 0, count: 1024).write(to: directory.appendingPathComponent("MelSpectrogram.mlmodelc"))
        }
        defer { try? fileManager.removeItem(at: cacheRoot) }

        let freed = TranscriptionModelStore.removeStaleModels(
            in: cacheRoot,
            keeping: ["openai_whisper-large-v3-v20240930_turbo_632MB"]
        )
        check(freed > 0, "cleanup reports the bytes it frees")
        check(fileManager.fileExists(atPath: kept.path), "cleanup keeps the active model")
        check(!fileManager.fileExists(atPath: stale.path), "cleanup removes an unused checkpoint")

        if failures.isEmpty {
            print("TranscriptionChecks: PASS")
            return 0
        }
        print("TranscriptionChecks: FAIL")
        for failure in failures { print("- \(failure)") }
        return 1
    }
}
