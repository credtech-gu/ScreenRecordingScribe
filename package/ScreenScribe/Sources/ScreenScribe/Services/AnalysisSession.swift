import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers
import ScreenScribeCore
import ScreenScribePipeline

@MainActor
@Observable
final class AnalysisSession {
    var phase: AnalysisPhase = .idle
    var progress: Double = 0
    var progressDetail: String = "Choose a screen-recording to begin."
    var warning: String?
    var errorMessage: String?
    var selectedURL: URL?
    var document: TranscriptDocument? {
        didSet {
            documentRevision &+= 1
            refreshRows()
        }
    }
    private(set) var documentRevision = 0
    private(set) var rows: [TranscriptRow] = []
    private(set) var activityTurns: [TranscriptActivityTurn] = []
    private(set) var activityTurnsByID: [String: TranscriptActivityTurn] = [:]
    private(set) var rowsByID: [String: TranscriptRow] = [:]
    private(set) var figureEntriesByEventID: [UUID: (URL, Double)] = [:]
    private(set) var figureNumberMap: [Int: (URL, Double)] = [:]
    private(set) var filteredActivityTurns: [TranscriptActivityTurn] = []
    private(set) var filteredActivityTurnIDs: [String] = []
    var searchQuery: String = "" {
        didSet {
            if oldValue != searchQuery { updateFilteredRows() }
        }
    }
    var selectedFormat: TranscriptFormat = .jordanHendersonWord
    var workingDirectory: URL?
    var lastExportURL: URL?
    var documentOriginURL: URL?
    var isDocumentDirty = false
    var lastSavedAt: Date?
    var saveRevision = 0

    /// The app shell follows this value when analysis finishes, so the analyst
    /// sees the editable transcript rather than remaining on the import form.
    var reviewRequestID = 0

    private var analysisTask: Task<Void, Never>?
    private let analyser = TranscriptAnalysisService()
    private let exporter = ExportService()


    var isRunning: Bool {
        switch phase {
        case .inspecting, .speech, .speechAssets, .diarization, .visuals, .alignment, .descriptions: true
        default: false
        }
    }

    var canSaveDocument: Bool { documentOriginURL != nil && document != nil }

    /// A prominent, actionable explanation when a recording has audio but the
    /// transcript contains no speech. Silence is not an error, but it must not
    /// look like an application or screen row won the "speaker" slot.
    var speechIssue: String? {
        guard let document, document.source.hasAudio, document.utterances.isEmpty else {
            return nil
        }
        let speechNotes = document.notes.filter { note in
            guard note.kind == .warning else { return false }
            let text = note.text.lowercased()
            return text.contains("speech") || text.contains("audio") || text.contains("intelligible")
        }
        return speechNotes.first?.text
            ?? "An audio track was present, but no speech was transcribed. Visual activity is still recorded."
    }

    func chooseRecording(url: URL) {
        selectedURL = url
        phase = .idle
        progress = 0
        progressDetail = "Ready to analyse \(url.lastPathComponent)."
        warning = nil
        errorMessage = nil
        document = nil
        lastExportURL = nil
        documentOriginURL = nil
        isDocumentDirty = false
        lastSavedAt = nil
    }

    /// Loads a completed batch item into the existing editable review path.
    /// The batch queue keeps only metadata, so the lossless JSON is decoded on
    /// demand rather than held in memory for every item.
    @discardableResult
    func openBatchDocument(at documentURL: URL, sourceURL: URL?) -> Bool {
        do {
            let document = try TranscriptDocumentStore.read(from: documentURL)
            analysisTask?.cancel()
            analysisTask = nil
            selectedURL = sourceURL
            workingDirectory = documentURL.deletingLastPathComponent()
            self.document = document
            documentOriginURL = documentURL
            isDocumentDirty = false
            lastSavedAt = nil
            phase = .complete
            progress = 1
            progressDetail = "Loaded a completed batch transcript for review."
            warning = nil
            errorMessage = nil
            lastExportURL = nil
            return true
        } catch {
            errorMessage = "The batch transcript could not be opened: \(error.localizedDescription)"
            return false
        }
    }

    func start(settings: AnalysisSettings) {
        guard let selectedURL else { return }
        var effectiveSettings = settings
        effectiveSettings.useImageClassification = true
        analysisTask?.cancel()
        phase = .inspecting
        progress = 0
        progressDetail = "Preparing local analysis."
        warning = nil
        errorMessage = nil
        document = nil
        lastExportURL = nil
        documentOriginURL = nil
        isDocumentDirty = false
        lastSavedAt = nil

        let directory = Self.makeWorkingDirectory(for: selectedURL)
        workingDirectory = directory
        let analyser = self.analyser
        analysisTask = Task {
            do {
                let result = try await analyser.analyse(
                    url: selectedURL,
                    settings: effectiveSettings,
                    workingDirectory: directory
                ) { [weak self] update in
                    Task { @MainActor in
                        guard let self, self.isRunning else { return }
                        let fraction = min(max(update.fraction, 0), 1)
                        if self.phase == update.phase,
                           abs(self.progress - fraction) < 0.002,
                           self.progressDetail == update.detail {
                            return
                        }
                        self.phase = update.phase
                        self.progress = fraction
                        self.progressDetail = update.detail
                        if let warning = update.warning { self.warning = warning }
                    }
                }
                guard !Task.isCancelled else { throw AnalysisError.cancelled }
                self.document = result
                self.phase = .complete
                self.progress = 1
                self.progressDetail = "Review the evidence, correct the transcript, then export."
                self.reviewRequestID += 1
            } catch is CancellationError {
                self.phase = .cancelled
                self.progressDetail = "The analysis was cancelled."
            } catch let error as AnalysisError {
                self.phase = .failed
                self.errorMessage = error.localizedDescription
                self.progressDetail = "Analysis stopped."
            } catch {
                self.phase = .failed
                self.errorMessage = error.localizedDescription
                self.progressDetail = "Analysis stopped."
            }
        }
    }

    func cancel() {
        analysisTask?.cancel()
        analysisTask = nil
        phase = .cancelled
        progressDetail = "The analysis was cancelled."
    }

    func updateRow(_ row: TranscriptRow, content: String, start: Double, end: Double, speaker: String) {
        guard var document else { return }
        document.applyRowEdit(id: row.id, content: content, start: start, end: end, speaker: speaker)
        self.document = document
        isDocumentDirty = true
    }

    func renameSpeaker(_ speaker: Speaker, to label: String) {
        guard var document else { return }
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let index = document.speakers.firstIndex(where: { $0.id == speaker.id }) {
            document.speakers[index].label = trimmed
            document.speakers[index].isUserConfirmed = true
        }
        self.document = document
        isDocumentDirty = true
    }

    /// Explicit save for a document loaded from a batch item. Single-recording
    /// analyses still use Export as their persistence boundary.
    @discardableResult
    func saveDocument() -> Bool {
        guard let documentOriginURL, let document else { return false }
        do {
            try TranscriptDocumentStore.write(document, to: documentOriginURL)
            isDocumentDirty = false
            lastSavedAt = .now
            saveRevision += 1
            NotificationCenter.default.post(
                name: .screenScribeTranscriptSaved,
                object: documentOriginURL
            )
            return true
        } catch {
            errorMessage = "The transcript could not be saved: \(error.localizedDescription)"
            return false
        }
    }

    func export(as format: TranscriptFormat? = nil, to directory: URL? = nil) {
        guard let document else { return }
        do {
            let url = try exporter.export(
                document: document,
                format: format ?? selectedFormat,
                to: directory,
                resourceDirectory: workingDirectory
            )
            lastExportURL = url
            warning = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func chooseExportDirectoryAndExport() {
        guard let directory = exporter.chooseDirectory() else { return }
        export(to: directory)
    }

    /// Shows the system Save panel for one format and writes exactly to the
    /// chosen file. Used by the Export screen's per-row Export buttons.
    func exportInteractively(as format: TranscriptFormat) {
        guard let document else { return }
        let panel = NSSavePanel()
        panel.title = "Export \(format.title)"
        panel.nameFieldStringValue = suggestedFilename(for: format, document: document)
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        if let type = UTType(filenameExtension: format.fileExtension) {
            panel.allowedContentTypes = [type]
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            lastExportURL = try exporter.export(
                document: document,
                format: format,
                toFile: url,
                resourceDirectory: workingDirectory
            )
            warning = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func suggestedFilename(for format: TranscriptFormat, document: TranscriptDocument) -> String {
        let base = ExportNaming.sanitizedFilename(document.source.filename, fallback: "screen-recording")
        return "\(base)\(format.filenameSuffix).\(format.fileExtension)"
    }

    func quickLookExport() {
        guard let lastExportURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([lastExportURL])
    }

    /// Rebuilds all derived collections once per document change. Views read
    /// the stored results instead of filtering or hitting the filesystem while
    /// evaluating their bodies.
    private func refreshRows() {
        let document = self.document
        rows = document?.rows ?? []
        activityTurns = document.map { ActivityTurnBuilder.build(from: $0) } ?? []
        activityTurnsByID = Dictionary(uniqueKeysWithValues: activityTurns.map { ($0.id, $0) })
        rowsByID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })

        var entries: [UUID: (URL, Double)] = [:]
        var numbered: [Int: (URL, Double)] = [:]
        if let document, let workingDirectory {
            var seen = Set<String>()
            var number = 1
            for event in document.screenEvents.sorted(by: { $0.start < $1.start }) {
                guard let filename = event.frameFilename,
                      seen.insert(filename).inserted
                else { continue }
                let url = workingDirectory.appendingPathComponent("frames/\(filename)")
                if FileManager.default.fileExists(atPath: url.path) {
                    entries[event.id] = (url, event.start)
                    numbered[number] = (url, event.start)
                }
                number += 1
            }
        }
        figureEntriesByEventID = entries
        figureNumberMap = numbered
        updateFilteredRows()
    }

    private func updateFilteredRows() {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            filteredActivityTurns = activityTurns
            filteredActivityTurnIDs = activityTurns.map(\.id)
            return
        }
        filteredActivityTurns = activityTurns.filter {
            $0.searchableText.localizedStandardContains(query)
        }
        filteredActivityTurnIDs = filteredActivityTurns.map(\.id)
    }

    /// Binary search over the sorted activity turns for the turn under playhead.
    func activityTurn(at time: Double) -> TranscriptActivityTurn? {
        guard !activityTurns.isEmpty else { return nil }
        var low = 0
        var high = activityTurns.count - 1
        var candidate: Int?
        while low <= high {
            let middle = (low + high) / 2
            if activityTurns[middle].start <= time {
                candidate = middle
                low = middle + 1
            } else {
                high = middle - 1
            }
        }
        guard let candidate else { return nil }
        let turn = activityTurns[candidate]
        return time < max(turn.end, turn.start + 0.01) ? turn : nil
    }

    private static func makeWorkingDirectory(for url: URL) -> URL {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let base = root.appendingPathComponent("ScreenScribe/Analyses", isDirectory: true)
        let identifier = "\(url.deletingPathExtension().lastPathComponent)-\(UUID().uuidString.prefix(8))"
        return base.appendingPathComponent(identifier, isDirectory: true)
    }
}
