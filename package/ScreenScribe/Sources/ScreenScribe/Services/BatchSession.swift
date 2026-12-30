import AppKit
import AVFoundation
import Foundation
import Observation
import OSLog
import ScreenScribeCore
import ScreenScribePipeline

/// Main-actor owner of the serial batch queue. Queue state is a value type so
/// every transition is explicit; the coordinator only sequences one analysis
/// task at a time and persists completed documents outside the queue.
@MainActor
@Observable
final class BatchSession {
    var queue = BatchQueue() {
        didSet {
            summary = queue.summary
            itemIDs = queue.items.map(\.id)
            persistState()
        }
    }
    private(set) var summary = BatchSummary()
    private(set) var itemIDs: [UUID] = []
    var settings = AnalysisSettings(
        localeIdentifier: TranscriptionLanguage.automaticIdentifier
    )
    var exportRoot: URL = ExportService.defaultExportDirectory()
    var selectedFormats: Set<TranscriptFormat> = [.jordanHendersonWord, .elan]
    var mediaPolicy: ExportMediaPolicy = .linkSource
    var isRunning = false
    var pauseRequested = false
    var stopMessage: String?
    var errorMessage: String?
    var activeBatchDirectory: URL?
    var isRestoredBatch = false
    var recentBatches: [BatchHistoryEntry] = []
    var notificationsEnabled: Bool = (UserDefaults.standard.object(forKey: "batchNotifications") as? Bool) ?? true {
        didSet { UserDefaults.standard.set(notificationsEnabled, forKey: "batchNotifications") }
    }

    /// Review routing. The app shell reads these and hands the persisted
    /// document to the existing `AnalysisSession`.
    var reviewRequestID = 0
    var reviewDocumentURL: URL?
    var reviewSourceURL: URL?

    private let processor = BatchItemProcessor()
    private let logger = Logger(subsystem: "se.credtech.screenscribe", category: "batch")
    private var runTask: Task<Void, Never>?
    private var workingRoot: URL?
    private var isRestoring = false
    private var batchStartedAt: Date?
    private var lastHistoryRecord = Date.distantPast
    private var suppressPersistence = false

    init() {
        restoreLastBatch()
        summary = queue.summary
        itemIDs = queue.items.map(\.id)
        refreshHistory()
    }

    var normalizedFormats: [TranscriptFormat] {
        BatchFormats.normalized(selectedFormats)
    }

    var canStart: Bool {
        !isRunning && queue.nextQueued() != nil
    }

    var canCancelAll: Bool {
        isRunning || summary.queued > 0
    }

    /// Approximate remaining wall-clock time from analysed media seconds and
    /// current throughput. Returns nil until enough progress exists.
    func estimatedRemaining(at now: Date = .now) -> TimeInterval? {
        guard isRunning, let batchStartedAt else { return nil }
        let elapsed = now.timeIntervalSince(batchStartedAt)
        guard elapsed > 1 else { return nil }

        var analysedSeconds: Double = 0
        var remainingSeconds: Double = 0
        let knownDurations = queue.items.compactMap(\.duration).filter { $0 > 0 }
        let averageDuration = knownDurations.isEmpty
            ? nil
            : knownDurations.reduce(0, +) / Double(knownDurations.count)

        for item in queue.items {
            let duration = item.duration ?? averageDuration
            switch item.status {
            case .completed:
                analysedSeconds += duration ?? 0
            case .running:
                let fraction = min(max(item.progress, 0), 1)
                if let duration {
                    analysedSeconds += duration * fraction
                    remainingSeconds += duration * (1 - fraction)
                }
            case .cancelled:
                analysedSeconds += (duration ?? 0) * min(max(item.progress, 0), 1)
            case .queued:
                remainingSeconds += duration ?? 0
            case .failed:
                break
            }
        }

        guard analysedSeconds > 0, remainingSeconds > 0 else { return nil }
        let rate = analysedSeconds / elapsed
        guard rate > 0 else { return nil }
        return remainingSeconds / rate
    }

    func estimatedRemainingText(at now: Date = .now) -> String? {
        guard let interval = estimatedRemaining(at: now) else { return nil }
        let seconds = max(1, Int(interval.rounded()))
        if seconds < 60 { return "< 1 min remaining" }
        if seconds < 3600 { return "\(Int((Double(seconds) / 60).rounded())) min remaining" }
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        return "\(hours) h \(minutes) min remaining"
    }

    func refreshHistory() {
        recentBatches = BatchHistoryStore.read().entries
            .filter { FileManager.default.fileExists(atPath: $0.batchDirectory.path) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    func openBatch(at directory: URL) {
        guard !isRunning else { return }
        let stateURL = directory.appendingPathComponent("batch-state.json")
        do {
            let state = try BatchStateStore.read(from: stateURL)
            isRestoring = true
            queue = state.queue
            queue.recoverInterruptedItems()
            settings = state.settings
            exportRoot = state.exportRoot
            selectedFormats = Set(state.formats)
            mediaPolicy = state.mediaPolicy
            activeBatchDirectory = state.batchDirectory
            workingRoot = state.workingRoot
            isRestoring = false
            isRestoredBatch = true
            let pending = queue.summary.queued
            stopMessage = pending > 0
                ? "Loaded \(state.batchDirectory.lastPathComponent) with \(pending) recording\(pending == 1 ? "" : "s") queued. Press Start to continue."
                : "Loaded \(state.batchDirectory.lastPathComponent). Completed transcripts remain available."
            persistState(force: true)
            refreshHistory()
        } catch {
            errorMessage = "The batch could not be opened: \(error.localizedDescription)"
        }
    }

    func forgetBatch(_ entry: BatchHistoryEntry) {
        BatchHistoryStore.remove(batchDirectory: entry.batchDirectory)
        refreshHistory()
    }

    func revealBatch(_ entry: BatchHistoryEntry) {
        NSWorkspace.shared.open(entry.batchDirectory)
    }

    func add(urls: [URL]) {
        let files = urls.filter { url in
            var isDirectory: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            return exists && !isDirectory.boolValue
        }
        let added = queue.add(urls: files)
        stopMessage = nil
        if added.isEmpty, !files.isEmpty {
            stopMessage = "Those recordings are already in the batch."
        } else if !added.isEmpty {
            do {
                try ensureBatchDirectory()
                persistState(force: true)
                let newItems = queue.items.filter { added.contains($0.id) }
                probeDurations(for: newItems)
            } catch {
                errorMessage = "The batch workspace could not be created: \(error.localizedDescription)"
            }
        }
    }

    func remove(ids: Set<UUID>) {
        for id in ids { _ = queue.remove(id) }
        resetIfEmpty()
    }

    func clearFinished() {
        _ = queue.clearFinished()
        resetIfEmpty()
    }

    func clearAll() {
        guard !isRunning else { return }
        _ = queue.clearAll()
        activeBatchDirectory = nil
        workingRoot = nil
        isRestoredBatch = false
        stopMessage = nil
        clearPersistedBatch()
    }

    func retry(_ id: UUID) {
        _ = queue.retry(id)
    }

    /// Re-writes all requested formats for a completed item using its persisted
    /// document. Existing files are versioned rather than overwritten.
    func reexport(_ id: UUID) {
        guard !isRunning,
              let item = queue.items.first(where: { $0.id == id }),
              let documentURL = item.documentURL,
              let directory = item.exportDirectory
        else { return }
        let formats = item.requestedFormats.isEmpty ? normalizedFormats : item.requestedFormats
        let policy = mediaPolicy
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let document = try TranscriptDocumentStore.read(from: documentURL)
                let outcome = try self.processor.export(
                    document: document,
                    sourceURL: item.sourceURL,
                    baseName: directory.lastPathComponent,
                    exportDirectory: directory,
                    formats: formats,
                    mediaPolicy: policy,
                    resourceDirectory: documentURL.deletingLastPathComponent()
                )
                self.queue.updateExportOutcome(
                    id,
                    exportedURLs: outcome.exportedURLs,
                    requestedFormats: outcome.requestedFormats,
                    failedFormats: outcome.failedFormats,
                    warnings: outcome.warnings
                )
                if outcome.warnings.isEmpty {
                    self.stopMessage = "Re-export finished for \(item.displayName)."
                } else {
                    self.stopMessage = "Re-export finished with warnings for \(item.displayName)."
                }
            } catch {
                self.errorMessage = "Re-export failed: \(error.localizedDescription)"
            }
        }
    }

    /// Called after an explicit Save in Review so the batch table can show that
    /// the item has edited content.
    func markDocumentEdited(documentURL: URL) {
        guard let item = queue.items.first(where: { $0.documentURL == documentURL }) else { return }
        queue.markEdited(item.id)
    }

    func start() {
        guard !isRunning, queue.nextQueued() != nil else { return }
        do {
            try ensureBatchDirectory()
        } catch {
            errorMessage = "The batch workspace could not be created: \(error.localizedDescription)"
            return
        }

        pauseRequested = false
        stopMessage = nil
        errorMessage = nil
        isRunning = true
        batchStartedAt = .now
        if notificationsEnabled {
            BatchNotifier.requestAuthorizationIfNeeded()
        }
        persistState(force: true)
        logger.notice("Batch started: queued=\(self.queue.summary.queued, privacy: .public) total=\(self.queue.summary.total, privacy: .public)")
        runTask = Task { [weak self] in
            await self?.runLoop()
        }
    }

    /// Finishes the recording that is running, then leaves every remaining item
    /// queued. Press Start again to continue.
    func pauseAfterCurrent() {
        guard isRunning else { return }
        pauseRequested = true
        stopMessage = "Pausing after the current recording."
    }

    /// Cancels the active analysis only. Completed items stay completed and
    /// queued items stay queued.
    func cancelActive() {
        guard isRunning else { return }
        stopMessage = "The active recording was cancelled. Queued recordings remain queued."
        runTask?.cancel()
    }

    /// Cancels the active analysis and every queued item. Completed items are
    /// preserved and remain exportable.
    func cancelAll() {
        let cancelled = queue.cancelAllQueued()
        if isRunning {
            stopMessage = "The batch was cancelled. Completed transcripts are kept."
            runTask?.cancel()
        } else if !cancelled.isEmpty {
            stopMessage = "Queued recordings were cancelled. Completed transcripts are kept."
        }
        persistState(force: true)
    }

    func requestReview(for item: BatchAnalysisItem) {
        guard let documentURL = item.documentURL else { return }
        reviewDocumentURL = documentURL
        reviewSourceURL = item.sourceURL
        reviewRequestID += 1
    }

    func revealExport(for item: BatchAnalysisItem) {
        if let directory = item.exportDirectory {
            NSWorkspace.shared.activateFileViewerSelecting([directory])
        } else if let url = item.exportedURLs.first {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    func openExportFolder() {
        if let activeBatchDirectory {
            NSWorkspace.shared.open(activeBatchDirectory)
        } else {
            NSWorkspace.shared.open(exportRoot)
        }
    }

    // MARK: - Queue execution

    private func runLoop() async {
        defer {
            isRunning = false
            runTask = nil
            pauseRequested = false
            batchStartedAt = nil
            persistState(force: true)
            updateDockBadge()
            if notificationsEnabled {
                BatchNotifier.notifyFinished(
                    completed: summary.completed,
                    failed: summary.failed,
                    cancelled: summary.cancelled,
                    queued: summary.queued
                )
            }
            logger.notice("Batch stopped: completed=\(self.summary.completed, privacy: .public) failed=\(self.summary.failed, privacy: .public) cancelled=\(self.summary.cancelled, privacy: .public) queued=\(self.summary.queued, privacy: .public)")
        }
        // Snapshot the batch profile so changing settings mid-run cannot make
        // two recordings in the same batch use different analysis parameters.
        var settings = self.settings
        settings.useImageClassification = true
        let formats = normalizedFormats
        let exportRoot = activeBatchDirectory
        let workingRoot = self.workingRoot
        let mediaPolicy = self.mediaPolicy

        while !Task.isCancelled {
            guard let item = queue.nextQueued(), queue.markRunning(item.id) else { break }
            let workingDirectory = workingDirectory(for: item, root: workingRoot)
            do {
                let outcome = try await processor.process(
                    url: item.sourceURL,
                    baseName: item.baseName,
                    settings: settings,
                    workingDirectory: workingDirectory,
                    exportRoot: exportRoot,
                    formats: formats,
                    mediaPolicy: mediaPolicy
                ) { [weak self] update in
                    Task { @MainActor [weak self] in
                        self?.apply(update, to: item.id)
                    }
                }
                try Task.checkCancellation()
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
                logger.notice("Item \(item.id.uuidString, privacy: .public) completed: duration=\(outcome.duration, privacy: .public)s warnings=\(outcome.exportWarnings.count, privacy: .public)")
            } catch {
                if Task.isCancelled || error is CancellationError || (error as? AnalysisError) == .cancelled {
                    queue.cancel(item.id)
                    logger.notice("Item \(item.id.uuidString, privacy: .public) cancelled")
                    break
                }
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                if let analysisError = error as? AnalysisError {
                    var modelDetail: String?
                    switch analysisError {
                    case .speechModelUnavailable(let detail), .insufficientDiskSpace(let detail):
                        modelDetail = detail
                    default:
                        break
                    }
                    if let modelDetail {
                        _ = queue.requeue(item.id, detail: "Waiting for the local speech model.")
                        stopMessage = "\(modelDetail) No further items were started; completed transcripts are kept."
                        logger.error("Batch stopped: shared speech model unavailable")
                        break
                    }
                }
                queue.fail(item.id, message: message)
                logger.error("Item \(item.id.uuidString, privacy: .public) failed")
                // Ordinary per-item failures do not stop the queue.
            }
            if pauseRequested { break }
        }

        if !Task.isCancelled, queue.nextQueued() == nil, stopMessage == nil {
            stopMessage = "Batch finished: \(summary.completed) completed, \(summary.failed) failed, \(summary.cancelled) cancelled."
            NSApplication.shared.requestUserAttention(.informationalRequest)
        }
        updateDockBadge()
    }

    private func apply(_ update: AnalysisProgress, to id: UUID) {
        let fraction = min(max(update.fraction, 0), 1)
        if let item = queue.items.first(where: { $0.id == id }),
           item.phase == update.phase,
           abs(item.progress - fraction) < 0.002,
           item.detail == update.detail {
            return
        }
        // Progress ticks can arrive hundreds of times during a model download.
        // The UI still observes them, but they should not rewrite batch state
        // to disk on every tick.
        suppressPersistence = true
        defer { suppressPersistence = false }
        queue.updateProgress(id, progress: fraction, phase: update.phase, detail: update.detail)
    }

    private func workingDirectory(for item: BatchAnalysisItem, root: URL?) -> URL {
        let base = root ?? Self.makeWorkingRoot(batchID: UUID().uuidString)
        return base.appendingPathComponent(item.id.uuidString, isDirectory: true)
    }

    private func probeDurations(for items: [BatchAnalysisItem]) {
        Task { @MainActor [weak self] in
            for item in items {
                let asset = AVURLAsset(url: item.sourceURL)
                guard let duration = try? await asset.load(.duration),
                      duration.seconds.isFinite
                else { continue }
                self?.queue.setDuration(item.id, duration: max(0, duration.seconds))
            }
        }
    }

    // MARK: - Persistence

    private func ensureBatchDirectory() throws {
        try FileManager.default.createDirectory(at: exportRoot, withIntermediateDirectories: true)
        if let activeBatchDirectory,
           FileManager.default.fileExists(atPath: activeBatchDirectory.path) {
            if workingRoot == nil {
                workingRoot = Self.makeWorkingRoot(batchID: UUID().uuidString)
            }
            return
        }
        let batchName = ExportNaming.batchFolderName()
        let directoryName = ExportNaming.uniqueDirectoryName(
            baseName: batchName,
            existing: ExportNaming.existingNames(in: exportRoot)
        )
        let batchDirectory = exportRoot.appendingPathComponent(directoryName, isDirectory: true)
        try FileManager.default.createDirectory(at: batchDirectory, withIntermediateDirectories: true)
        activeBatchDirectory = batchDirectory
        workingRoot = Self.makeWorkingRoot(batchID: UUID().uuidString)
        isRestoredBatch = false
    }

    private func persistState(force: Bool = false) {
        guard force || !suppressPersistence else { return }
        guard !isRestoring,
              let batchDirectory = activeBatchDirectory,
              let workingRoot
        else { return }
        let state = BatchState(
            batchDirectory: batchDirectory,
            workingRoot: workingRoot,
            exportRoot: exportRoot,
            settings: settings,
            formats: normalizedFormats,
            mediaPolicy: mediaPolicy,
            queue: queue
        )
        try? BatchStateStore.writeLast(state)
        try? BatchStateStore.write(state, to: batchDirectory.appendingPathComponent("batch-state.json"))
        let now = Date()
        if force || now.timeIntervalSince(lastHistoryRecord) > 3 {
            lastHistoryRecord = now
            _ = BatchHistoryStore.record(state)
            recentBatches = BatchHistoryStore.read().entries
                .filter { FileManager.default.fileExists(atPath: $0.batchDirectory.path) }
                .sorted { $0.updatedAt > $1.updatedAt }
        }
        updateDockBadge()
    }

    private func restoreLastBatch() {
        let state: BatchState
        do {
            guard let stored = try BatchStateStore.readLast() else { return }
            state = stored
        } catch {
            logger.error("Could not restore batch state; clearing it")
            BatchStateStore.clearLast()
            return
        }
        guard FileManager.default.fileExists(atPath: state.batchDirectory.path) else {
            BatchStateStore.clearLast()
            return
        }
        isRestoring = true
        queue = state.queue
        queue.recoverInterruptedItems()
        settings = state.settings
        exportRoot = state.exportRoot
        selectedFormats = Set(state.formats)
        mediaPolicy = state.mediaPolicy
        activeBatchDirectory = state.batchDirectory
        workingRoot = state.workingRoot
        isRestoring = false
        isRestoredBatch = true
        let unfinished = queue.summary.queued
        logger.notice("Restored batch: total=\(self.queue.summary.total, privacy: .public) queued=\(unfinished, privacy: .public) completed=\(self.queue.summary.completed, privacy: .public)")
        if unfinished > 0 {
            stopMessage = "Restored a previous batch with \(unfinished) recording\(unfinished == 1 ? "" : "s") remaining. Press Start to continue."
        } else {
            stopMessage = "Restored a previous batch. Completed transcripts remain available."
        }
    }

    private func clearPersistedBatch() {
        BatchStateStore.clearLast()
        if let batchDirectory = activeBatchDirectory {
            try? FileManager.default.removeItem(
                at: batchDirectory.appendingPathComponent("batch-state.json")
            )
        }
    }

    private func resetIfEmpty() {
        guard queue.items.isEmpty, !isRunning else { return }
        activeBatchDirectory = nil
        workingRoot = nil
        isRestoredBatch = false
        clearPersistedBatch()
    }

    private func updateDockBadge() {
        let pending = summary.queued + summary.running
        NSApplication.shared.dockTile.badgeLabel = pending > 0 ? "\(pending)" : nil
    }

    private static func makeWorkingRoot(batchID: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base
            .appendingPathComponent("ScreenScribe/Batches", isDirectory: true)
            .appendingPathComponent(batchID, isDirectory: true)
    }
}
