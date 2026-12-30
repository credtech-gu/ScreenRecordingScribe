import Foundation
import ScreenScribeCore

public struct TranscriptAnalysisService: Sendable {
    private let mediaInspector = MediaInspectionService()
    private let audioConverter = AudioConversionService()
    private let speechService = BatchTranscriptionService()
    private let visualService = VisualAnalysisService()

    public init() {}

    public func analyse(
        url: URL,
        settings: AnalysisSettings,
        workingDirectory: URL,
        progress: @escaping @Sendable (AnalysisProgress) -> Void
    ) async throws -> TranscriptDocument {
        progress(AnalysisProgress(phase: .inspecting, fraction: 0.01, detail: "Reading media metadata."))
        let source = try await mediaInspector.inspect(url: url)
        do {
            try FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
        } catch {
            throw AnalysisError.mediaReadFailure("Could not create the analysis workspace: \(error.localizedDescription)")
        }

        var notes: [EditorialNote] = []
        let audioURL = workingDirectory.appendingPathComponent("speech-16khz.wav")
        var speech = SpeechTranscript(
            utterances: [],
            speakers: [.participant],
            localeIdentifier: settings.localeIdentifier,
            warnings: [],
            hasUsableAudio: false
        )
        if source.hasAudio {
            progress(AnalysisProgress(phase: .speechAssets, fraction: 0.03, detail: "Preparing local audio extraction."))
            do {
                _ = try audioConverter.convertAudio(from: url, to: audioURL)
                progress(AnalysisProgress(phase: .speechAssets, fraction: 0.08, detail: "Starting the local speech model."))
                speech = try await speechService.transcribe(
                    audioURL: audioURL,
                    localeIdentifier: settings.localeIdentifier
                ) { update in
                    let phase: AnalysisPhase = switch update.stage {
                    case .downloadingModels, .optimizingModels: .speechAssets
                    case .separatingSpeakers: .diarization
                    case .transcribing, .aligning: .speech
                    }
                    progress(AnalysisProgress(
                        phase: phase,
                        fraction: min(0.48, 0.08 + update.fraction * 0.40),
                        detail: update.detail
                    ))
                }
            } catch let error as AnalysisError {
                switch error {
                case .speechModelUnavailable, .insufficientDiskSpace:
                    throw error
                default:
                    notes.append(EditorialNote(at: 0, kind: .warning, text: error.localizedDescription))
                }
            } catch {
                notes.append(EditorialNote(at: 0, kind: .warning, text: "Speech could not be transcribed: \(error.localizedDescription)"))
            }
        } else {
            notes.append(EditorialNote(at: 0, kind: .warning, text: "No audio track was present; this document records visual activity only."))
        }
        for warning in speech.warnings {
            notes.append(EditorialNote(at: 0, kind: .warning, text: warning))
        }
        if source.hasAudio && speech.hasUsableAudio && speech.utterances.isEmpty {
            notes.append(EditorialNote(at: 0, kind: .warning, text: "An audio track was present but no intelligible speech was recognised; visual activity is still transcribed."))
        }

        progress(AnalysisProgress(phase: .visuals, fraction: 0.50, detail: "Sampling the screen and reading on-screen text."))
        let visual = try await visualService.analyse(
            url: url,
            source: source,
            settings: settings,
            workingDirectory: workingDirectory
        ) { fraction, detail in
            progress(AnalysisProgress(phase: .visuals, fraction: 0.50 + fraction * 0.38, detail: detail))
        }
        for warning in visual.warnings {
            notes.append(EditorialNote(at: 0, kind: .warning, text: warning))
        }

        progress(AnalysisProgress(phase: .alignment, fraction: 0.89, detail: "Aligning talk and visible activity."))
        var speakers: [Speaker] = []
        if !speech.utterances.isEmpty {
            speakers = speech.speakers.isEmpty ? [.participant] : speech.speakers
            if speech.usedDiarization {
                notes.append(
                    EditorialNote(
                        at: 0,
                        kind: .method,
                        text: "Speaker labels come from local voice separation by SpeakerKit. Short overlaps and similar voices can still be misassigned, so confirm names before export."
                    )
                )
            } else {
                notes.append(
                    EditorialNote(
                        at: 0,
                        kind: .method,
                        text: "Speaker separation did not produce distinct voices, so the transcript keeps a single participant lane."
                    )
                )
            }
        }
        if speakers.isEmpty { speakers.append(Speaker.unknown) }

        // Cross-platform inference is conservative. Record the evidence limit
        // explicitly when Windows/mobile chrome does not expose a readable host
        // application name, so analysts do not treat a service label as a brand.
        let inferredApps = Set(visual.events.compactMap { $0.application?.displayName })
        if source.hasAudio == false || inferredApps.contains("Web browser") || inferredApps.isEmpty {
            notes.append(
                EditorialNote(
                    at: 0,
                    kind: .method,
                    text: "Application focus is inferred from visible chrome. On Windows and mobile recordings, a host app may be hidden or only a browser URL/tab may be readable; 'Web browser — service/page' therefore records the observable activity without claiming a browser brand."
                )
            )
        }

        let events = visual.events

        var document = TranscriptDocument(
            source: source,
            settings: settings,
            speakers: speakers,
            utterances: speech.utterances,
            screenEvents: events,
            notes: notes
        )
        document.settings.localeIdentifier = speech.localeIdentifier
        TranscriptEditing.sort(&document)
        progress(AnalysisProgress(phase: .complete, fraction: 1, detail: "Transcript ready for review and export."))
        return document
    }
}
