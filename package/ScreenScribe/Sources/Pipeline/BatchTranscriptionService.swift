import AVFoundation
import CoreML
import Foundation
import ScreenScribeCore
import SpeakerKit
import WhisperKit

/// Local speech result for one recording. Diarization is optional: a failed
/// separation still returns a usable single-lane transcript.
public struct SpeechTranscript: Sendable {
    public var utterances: [Utterance]
    public var speakers: [Speaker]
    public var localeIdentifier: String
    public var warnings: [String]
    public var hasUsableAudio: Bool
    public var usedDiarization: Bool

    public init(
        utterances: [Utterance],
        speakers: [Speaker],
        localeIdentifier: String,
        warnings: [String],
        hasUsableAudio: Bool,
        usedDiarization: Bool = false
    ) {
        self.utterances = utterances
        self.speakers = speakers
        self.localeIdentifier = localeIdentifier
        self.warnings = warnings
        self.hasUsableAudio = hasUsableAudio
        self.usedDiarization = usedDiarization
    }
}

/// Batch transcription and speaker diarization on Apple silicon using
/// WhisperKit and SpeakerKit. Models are downloaded once into Application
/// Support, compiled for the local chip by Core ML, then reused offline.
public struct BatchTranscriptionService: Sendable {
    public var modelsRoot: URL
    public var lowMemoryOverride: Bool?

    public init(modelsRoot: URL? = nil, lowMemoryOverride: Bool? = nil) {
        self.modelsRoot = modelsRoot ?? TranscriptionModelStore.defaultRoot
        self.lowMemoryOverride = lowMemoryOverride
    }

    /// Session-wide ANE health. After a timeout the process cannot safely load
    /// another model (Core ML's compiler mutex stays held).
    private static let aneCompileState = ANECompileState()
    private static let aneTimeoutKey = "ScreenScribeANECompileTimedOutAt"

    /// `SCREENSCRIBE_DISABLE_ANE=1` forces the GPU, for diagnostics on a Mac
    /// with a wedged Neural Engine compiler. A recent timeout also skips ANE
    /// until the next launch window so a relaunch recovers.
    private static var shouldSkipANE: Bool {
        switch ProcessInfo.processInfo.environment["SCREENSCRIBE_DISABLE_ANE"]?.lowercased() {
        case "1", "true", "yes": return true
        default: break
        }
        guard let date = UserDefaults.standard.object(forKey: aneTimeoutKey) as? Date else {
            return false
        }
        return Date().timeIntervalSince(date) < 86_400
    }

    private static func recordANETimeout() {
        UserDefaults.standard.set(Date(), forKey: aneTimeoutKey)
    }

    private static func clearANETimeout() {
        UserDefaults.standard.removeObject(forKey: aneTimeoutKey)
    }

    public func transcribe(
        audioURL: URL,
        localeIdentifier: String,
        progress: @escaping @Sendable (TranscriptionProgressUpdate) -> Void
    ) async throws -> SpeechTranscript {
        let audioProfile = try audioLevelProfile(at: audioURL)
        guard audioProfile.hasUsableSignal else {
            return SpeechTranscript(
                utterances: [],
                speakers: [.participant],
                localeIdentifier: localeIdentifier,
                warnings: ["The recording contains an audio track but no usable speech signal. Screen activity is still transcribed."],
                hasUsableAudio: false
            )
        }

        let hardware = TranscriptionHardware.current()
        let plan = TranscriptionModelPlan.recommended(
            hardware: hardware,
            lowMemoryOverride: lowMemoryOverride ?? Self.environmentLowMemoryOverride
        )

        try Task.checkCancellation()
        TranscriptionModelStore.removeStaleModels(
            in: modelsRoot,
            keeping: [
                "openai_whisper-\(TranscriptionModelPlan.defaultVariant)",
                "openai_whisper-\(TranscriptionModelPlan.fallbackVariant)"
            ]
        )

        let samples = try loadAudioSamples(at: audioURL)
        guard !samples.isEmpty else {
            throw AnalysisError.mediaReadFailure("The extracted audio track is empty.")
        }

        var warnings: [String] = []
        if plan.isLowMemory {
            warnings.append(
                "Low-memory mode is active on this \(hardware.memoryDescription) Mac, so quantized Whisper small is used. Speaker detection runs first and its models are released before transcription."
            )
        }
        if hardware.isThermallyConstrained {
            warnings.append("This Mac is warm, so the low-memory model was selected to avoid sustained thermal load.")
        }

        // Download first so progress advances forward; on constrained memory
        // only the in-memory inference order is sequential.
        let modelFolder = try await ensureWhisperModel(
            plan: plan,
            progress: progress
        )

        // MARK: Speaker detection (first on constrained memory)

        var turns: [DiarizedSpeakerTurn] = []
        let pyannoteConfig = PyannoteConfig(
            downloadBase: modelsRoot.path,
            download: false,
            load: false,
            verbose: false,
            logLevel: .error
        )
        // Route both Pyannote models to the Neural Engine, matching the Whisper
        // audio encoder, so fanless Macs stay cool.
        pyannoteConfig.diarizer = SpeakerKitDiarizer.pyannote(
            config: pyannoteConfig,
            segmenterModelInfo: .segmenter(computeUnits: .cpuAndNeuralEngine),
            embedderModelInfo: .embedder(computeUnits: .cpuAndNeuralEngine),
            pldaModelInfo: .plda()
        )
        var speakerKit: SpeakerKit? = try? await SpeakerKit(pyannoteConfig)
        // The custom-diarizer initialiser skips downloading. Enable it now so
        // the explicit download below is permitted without a blocking init.
        pyannoteConfig.download = true

        if let kit = speakerKit {
            do {
                progress(
                    TranscriptionProgressUpdate(
                        stage: .separatingSpeakers,
                        fraction: 0.30,
                        detail: "Preparing local speaker models."
                    )
                )
                // SpeakerKit inherits an identical `downloadModels(progressCallback:)`
                // from ArgmaxCore, so the progress overload is ambiguous. The
                // protocol method is unambiguous and downloads the same models.
                try await kit.diarizer.downloadModels()
                let diarization = try await kit.diarize(
                    audioArray: samples,
                    options: PyannoteDiarizationOptions()
                ) { update in
                    let fraction = update.fractionCompleted
                    progress(
                        TranscriptionProgressUpdate(
                            stage: .separatingSpeakers,
                            fraction: 0.34 + min(max(fraction, 0), 1) * 0.18,
                            detail: "Separating speakers locally…"
                        )
                    )
                }
                turns = diarization.segments.compactMap { segment in
                    guard let index = segment.speaker.speakerId else { return nil }
                    return DiarizedSpeakerTurn(
                        speakerIndex: index,
                        start: Double(segment.startTime),
                        end: Double(segment.endTime)
                    )
                }
                if turns.isEmpty {
                    warnings.append("Speaker detection found no distinct voice segments; the transcript uses a single speaker lane.")
                }
            } catch {
                warnings.append("Speaker detection could not run: \(error.localizedDescription). The transcript uses a single speaker lane.")
            }
        } else {
            warnings.append("Speaker detection is unavailable; the transcript uses a single speaker lane.")
        }

        if !plan.keepsBothModelsLoaded {
            await speakerKit?.unloadModels()
            speakerKit = nil
            pyannoteConfig.diarizer = nil
        }

        try Task.checkCancellation()

        // MARK: Whisper transcription

        progress(
            TranscriptionProgressUpdate(
                stage: .optimizingModels,
                fraction: 0.60,
                detail: "Optimizing \(plan.displayName) for this Mac. This one-time step can take a minute."
            )
        )

        if Self.aneCompileState.timedOutThisProcess {
            throw AnalysisError.speechModelUnavailable(
                "Neural Engine compilation stalled earlier in this session. Quit and reopen ScreenRecordingScribe; the next run uses the GPU automatically."
            )
        }

        var loadedWhisper: WhisperKit?
        if !Self.shouldSkipANE {
            let aneOptions = ModelComputeOptions(
                melCompute: .cpuOnly,
                audioEncoderCompute: .cpuAndNeuralEngine,
                textDecoderCompute: .cpuAndNeuralEngine
            )
            do {
                loadedWhisper = try await loadWhisper(
                    config: WhisperKitConfig(
                        model: plan.variant,
                        downloadBase: modelsRoot,
                        modelFolder: modelFolder.path,
                        computeOptions: aneOptions,
                        verbose: false,
                        logLevel: .error,
                        prewarm: plan.isLowMemory,
                        load: true,
                        download: false
                    ),
                    timeout: Self.modelLoadTimeout
                ) { seconds in
                    progress(
                        TranscriptionProgressUpdate(
                            stage: .optimizingModels,
                            fraction: 0.60,
                            detail: "Optimizing \(plan.displayName) for this Mac… \(seconds) s. This one-time step can take a few minutes."
                        )
                    )
                }
                Self.clearANETimeout()
            } catch is ModelLoadTimeout {
                // A stalled ANE compile holds Core ML's compiler mutex, so a
                // GPU retry in the same process would block too. Remember the
                // failure and let the next launch start on the GPU.
                Self.aneCompileState.markTimedOut()
                Self.recordANETimeout()
                throw AnalysisError.speechModelUnavailable(
                    "Neural Engine compilation timed out on this Mac. Quit and reopen ScreenRecordingScribe; the next run uses the GPU automatically."
                )
            } catch {
                // A load that fails outright leaves no compiler lock behind,
                // so the GPU fallback below is safe.
            }
        }

        if loadedWhisper == nil {
            let gpuOptions = ModelComputeOptions(
                melCompute: .cpuOnly,
                audioEncoderCompute: .cpuAndGPU,
                textDecoderCompute: .cpuAndGPU
            )
            do {
                loadedWhisper = try await loadWhisper(
                    config: WhisperKitConfig(
                        model: plan.variant,
                        downloadBase: modelsRoot,
                        modelFolder: modelFolder.path,
                        computeOptions: gpuOptions,
                        verbose: false,
                        logLevel: .error,
                        prewarm: plan.isLowMemory,
                        load: true,
                        download: false
                    ),
                    timeout: 600
                ) { seconds in
                    progress(
                        TranscriptionProgressUpdate(
                            stage: .optimizingModels,
                            fraction: 0.64,
                            detail: "Loading \(plan.displayName) on the GPU… \(seconds) s."
                        )
                    )
                }
            } catch {
                throw AnalysisError.speechModelUnavailable(
                    "The local Whisper model could not be loaded on the GPU: \(error.localizedDescription)"
                )
            }
        }

        guard let whisper = loadedWhisper else {
            throw AnalysisError.speechModelUnavailable("The local Whisper model did not load.")
        }

        let languageCode = TranscriptionLanguage.languageCode(from: localeIdentifier)
        let options = DecodingOptions(
            task: .transcribe,
            language: languageCode,
            detectLanguage: languageCode == nil,
            skipSpecialTokens: true,
            wordTimestamps: true,
            chunkingStrategy: .vad
        )

        progress(
            TranscriptionProgressUpdate(
                stage: .transcribing,
                fraction: 0.70,
                detail: "Transcribing speech on this Mac."
            )
        )

        let duration = Double(samples.count) / Double(WhisperKit.sampleRate)
        let highWater = ProgressHighWaterMark()
        var words: [TimedWord] = []
        do {
            let results = try await whisper.transcribe(
                audioArray: samples,
                decodeOptions: options
            ) { _ in
                if Task.isCancelled { return false }
                return nil
            } segmentCallback: { segments in
                let end = segments.map { Double($0.end) }.max() ?? 0
                guard duration > 0 else { return }
                let fraction = highWater.update(min(max(end / duration, 0), 1))
                let percent = Int((fraction * 100).rounded())
                progress(
                    TranscriptionProgressUpdate(
                        stage: .transcribing,
                        fraction: 0.70 + fraction * 0.26,
                        detail: percent > 0
                            ? "Transcribing speech… \(percent)%"
                            : "Transcribing speech on this Mac."
                    )
                )
            }
            words = Self.timedWords(from: results)
        } catch is CancellationError {
            throw AnalysisError.cancelled
        } catch {
            throw AnalysisError.speechModelUnavailable(
                "Whisper could not transcribe this recording: \(error.localizedDescription)"
            )
        }

        await whisper.unloadModels()

        try Task.checkCancellation()

        progress(
            TranscriptionProgressUpdate(
                stage: .aligning,
                fraction: 0.98,
                detail: "Aligning speakers and words."
            )
        )

        let speakerList = turns.isEmpty
            ? [Speaker.participant]
            : SpeakerAlignment.speakers(for: turns)

        let utterances: [Utterance]
        if turns.isEmpty {
            utterances = SpeakerAlignment.buildUtterances(
                words: words,
                turns: [],
                speakerID: { _ in Speaker.participant.id }
            )
        } else {
            utterances = SpeakerAlignment.buildUtterances(
                words: words,
                turns: turns,
                speakerID: { index in "speaker-\(index)" }
            )
        }

        // Release the diarizer after alignment. SpeakerKit and its Pyannote
        // config reference each other, so break the cycle explicitly to keep
        // memory flat across repeated analyses.
        await speakerKit?.unloadModels()
        speakerKit = nil
        pyannoteConfig.diarizer = nil

        // Do not advertise a diarized voice that ended up with no words.
        let usedSpeakerIDs = Set(utterances.map(\.speakerID))
        let speakingVoices = speakerList.filter { usedSpeakerIDs.contains($0.id) }

        let resolvedLocale = localeIdentifier.isEmpty
            ? (Locale.current.language.languageCode?.identifier ?? "en")
            : localeIdentifier

        return SpeechTranscript(
            utterances: utterances,
            speakers: speakingVoices.isEmpty ? [.participant] : speakingVoices,
            localeIdentifier: resolvedLocale,
            warnings: warnings,
            hasUsableAudio: audioProfile.hasUsableSignal,
            usedDiarization: !turns.isEmpty
        )
    }

    // MARK: - Model loading

    private struct ModelLoadTimeout: Error {}

    /// Default timeout for the one-time Core ML specialisation. A healthy ANE
    /// compile finishes well inside this; a wedged ANE compiler does not.
    private static var modelLoadTimeout: Double {
        if let raw = ProcessInfo.processInfo.environment["SCREENSCRIBE_MODEL_LOAD_TIMEOUT"],
           let value = Double(raw), value >= 5 {
            return value
        }
        return 180
    }

    /// Loads WhisperKit off the calling task so a stuck ANE compile can be
    /// abandoned. The abandoned load keeps its own XPC thread and is discarded
    /// if it ever completes after the timeout.
    private func loadWhisper(
        config: WhisperKitConfig,
        timeout: Double,
        onTick: (@Sendable (Int) -> Void)? = nil
    ) async throws -> WhisperKit {
        let ticker = Task {
            var elapsed = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                if Task.isCancelled { break }
                elapsed += 5
                onTick?(elapsed)
            }
        }
        defer { ticker.cancel() }
        let configBox = UncheckedSendableBox(config)
        let loader = Task.detached(priority: .userInitiated) {
            () -> Result<UncheckedSendableBox<WhisperKit>, Error> in
            do {
                let kit = try await WhisperKit(configBox.value)
                return .success(UncheckedSendableBox(kit))
            } catch {
                return .failure(error)
            }
        }
        let race = LoadRace()
        return try await withCheckedThrowingContinuation { continuation in
            Task {
                let result = await loader.value
                guard race.claim() else { return }
                switch result {
                case .success(let box):
                    continuation.resume(returning: box.value)
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }
            Task {
                do {
                    try await Task.sleep(for: .seconds(timeout))
                } catch {
                    if race.claim() { continuation.resume(throwing: CancellationError()) }
                    return
                }
                guard race.claim() else { return }
                continuation.resume(throwing: ModelLoadTimeout())
            }
        }
    }

    // MARK: - Models

    /// Optional override for constrained-device verification and advanced use:
    /// `SCREENSCRIBE_LOW_MEMORY=1` forces the quantized small model, `0` forces
    /// the default large model.
    private static var environmentLowMemoryOverride: Bool? {
        switch ProcessInfo.processInfo.environment["SCREENSCRIBE_LOW_MEMORY"]?.lowercased() {
        case "1", "true", "yes": true
        case "0", "false", "no": false
        default: nil
        }
    }

    private func ensureWhisperModel(
        plan: TranscriptionModelPlan,
        progress: @escaping @Sendable (TranscriptionProgressUpdate) -> Void
    ) async throws -> URL {
        if let existing = Self.locateModel(folderName: plan.folderName, in: modelsRoot) {
            return existing
        }

        let required: Int64 = plan.isLowMemory ? 450_000_000 : 1_200_000_000
        if let free = TranscriptionModelStore.freeSpace(at: modelsRoot), free < required {
            throw AnalysisError.insufficientDiskSpace(
                "Downloading \(plan.displayName) needs about \(ByteCountFormatter.string(fromByteCount: required, countStyle: .file)) free. Free up space and try again."
            )
        }

        progress(
            TranscriptionProgressUpdate(
                stage: .downloadingModels,
                fraction: 0.02,
                detail: "Downloading \(plan.displayName) from Hugging Face."
            )
        )

        do {
            return try await WhisperKit.download(
                variant: plan.variant,
                downloadBase: modelsRoot
            ) { update in
                let fraction = update.fractionCompleted
                let percent = Int((min(max(fraction, 0), 1) * 100).rounded())
                progress(
                    TranscriptionProgressUpdate(
                        stage: .downloadingModels,
                        fraction: 0.02 + min(max(fraction, 0), 1) * 0.28,
                        detail: percent > 0
                            ? "Downloading \(plan.displayName)… \(percent)%"
                            : "Downloading \(plan.displayName)…"
                    )
                )
            }
        } catch {
            throw AnalysisError.speechModelUnavailable(
                "The local model could not be downloaded: \(error.localizedDescription)"
            )
        }
    }

    /// Finds an already downloaded model without contacting Hugging Face.
    private static func locateModel(folderName: String, in root: URL) -> URL? {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: root.path),
              let enumerator = fileManager.enumerator(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
              ) else { return nil }
        for case let url as URL in enumerator {
            guard url.lastPathComponent == folderName else { continue }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
            guard values?.isDirectory == true else { continue }
            let contents = (try? fileManager.contentsOfDirectory(atPath: url.path)) ?? []
            if contents.contains(where: { $0.hasPrefix("MelSpectrogram") || $0.hasPrefix("AudioEncoder") }) {
                return url
            }
        }
        return nil
    }

    // MARK: - Audio and words

    private func loadAudioSamples(at url: URL) throws -> [Float] {
        do {
            return try AudioProcessor.loadAudioAsFloatArray(fromPath: url.path)
        } catch {
            throw AnalysisError.mediaReadFailure("Extracted audio could not be read: \(error.localizedDescription)")
        }
    }

    private static func timedWords(from results: [TranscriptionResult]) -> [TimedWord] {
        var words: [TimedWord] = []
        for result in results {
            let language = result.language.isEmpty ? nil : result.language
            for segment in result.segments {
                if let segmentWords = segment.words, !segmentWords.isEmpty {
                    for word in segmentWords {
                        words.append(
                            TimedWord(
                                text: word.word,
                                start: Double(word.start),
                                end: max(Double(word.end), Double(word.start) + 0.01),
                                confidence: Double(word.probability),
                                language: language
                            )
                        )
                    }
                } else {
                    let text = segment.text
                    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                    words.append(
                        TimedWord(
                            text: text,
                            start: Double(segment.start),
                            end: max(Double(segment.end), Double(segment.start) + 0.01),
                            confidence: nil,
                            language: language
                        )
                    )
                }
            }
        }
        return words.sorted { $0.start < $1.start }
    }

    private struct AudioLevelProfile {
        var hasUsableSignal: Bool
    }

    private func audioLevelProfile(at url: URL) throws -> AudioLevelProfile {
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: url)
        } catch {
            throw AnalysisError.mediaReadFailure("Extracted audio could not be opened: \(error.localizedDescription)")
        }
        let frameCount: AVAudioFrameCount = 4096
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frameCount) else {
            return AudioLevelProfile(hasUsableSignal: false)
        }
        var peak: Float = 0
        var totalFrames = 0
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: frameCount)
            guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { break }
            totalFrames += Int(buffer.frameLength)
            for channel in 0..<Int(buffer.format.channelCount) {
                let samples = channels[channel]
                for index in 0..<Int(buffer.frameLength) {
                    peak = max(peak, abs(samples[index]))
                    if peak >= 0.0005 { break }
                }
            }
            if peak >= 0.0005 { break }
        }
        return AudioLevelProfile(hasUsableSignal: peak >= 0.0005 && totalFrames > 0)
    }
}

/// Small wrapper for reading a Foundation object from a `@Sendable` callback.
private final class UncheckedSendableBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) {
        self.value = value
    }
}

/// Ensures exactly one side of a load/timeout race resumes the continuation.
private final class LoadRace: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}

/// Keeps transcription progress monotonic when VAD chunks report concurrently.
private final class ProgressHighWaterMark: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Double = 0

    func update(_ candidate: Double) -> Double {
        lock.lock()
        defer { lock.unlock() }
        value = max(value, candidate)
        return value
    }
}

/// Tracks a wedged Neural Engine compiler for the life of the process.
private final class ANECompileState: @unchecked Sendable {
    private let lock = NSLock()
    private var timedOut = false

    var timedOutThisProcess: Bool {
        lock.lock()
        defer { lock.unlock() }
        return timedOut
    }

    func markTimedOut() {
        lock.lock()
        timedOut = true
        lock.unlock()
    }
}
